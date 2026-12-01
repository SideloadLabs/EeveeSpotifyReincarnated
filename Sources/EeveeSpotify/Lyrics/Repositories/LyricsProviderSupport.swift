import Foundation

/// Plumbing shared by the lrc.red and LiriQo lyrics repositories
/// (`LrcRedLyricsRepository` and `LiriQoLyricsRepository`): the
/// identifying User-Agent both providers are asked to send, the
/// bounded synchronous request both sessions are driven with, the
/// guard every adopted translation passes through, the title/artist
/// normalization both candidate pickers match with, and the parser
/// for the TTML document shape both providers serve.
enum LyricsProviderSupport {
    /// lrc.red's terms require an identifying User-Agent; LiriQo
    /// receives the same one so both providers can tell this client
    /// apart from generic traffic.
    static let userAgent = "EeveeSpotifyReincarnated v\(EeveeSpotify.version) (+https://github.com/SideloadLabs/EeveeSpotifyReincarnated; contact: https://github.com/SideloadLabs/EeveeSpotifyReincarnated/issues)"

    static func makeSession(timeout: TimeInterval) -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpAdditionalHeaders = [
            "User-Agent": userAgent
        ]
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = timeout
        configuration.allowsExpensiveNetworkAccess = true
        configuration.allowsConstrainedNetworkAccess = true
        configuration.waitsForConnectivity = false
        return URLSession(configuration: configuration)
    }

    static func perform(
        _ stringUrl: String,
        session: URLSession,
        logTag: String
    ) throws -> (Data, Int) {
        guard let url = URL(string: stringUrl) else {
            throw LyricsError.decodingError
        }

        var request = URLRequest(url: url)
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")

        let semaphore = DispatchSemaphore(value: 0)
        var data: Data?
        var statusCode = 0
        var error: Error?

        let task = session.dataTask(with: request) { responseData, response, err in
            data = responseData
            statusCode = (response as? HTTPURLResponse)?.statusCode ?? 0
            error = err
            semaphore.signal()
        }

        task.resume()

        // Bounded wait: the session's own request timeout plus slack.
        // A completion that never fires must not block the calling
        // worker forever; on timeout the task is cancelled and the
        // request is treated as a transient failure.
        let waitTimeout = session.configuration.timeoutIntervalForRequest + 5

        if semaphore.wait(timeout: .now() + waitTimeout) == .timedOut {
            task.cancel()
            writeDebugLog("[\(logTag)] Request timed out for \(stringUrl)")
            throw LyricsError.unknownError
        }

        if let error = error {
            writeDebugLog("[\(logTag)] Request error for \(stringUrl): \(error)")
            throw error
        }

        guard let data else {
            writeDebugLog("[\(logTag)] No data returned for \(stringUrl)")
            throw LyricsError.decodingError
        }

        writeDebugLog("[\(logTag)] \(stringUrl) -> \(data.count) bytes (HTTP \(statusCode))")
        return (data, statusCode)
    }

    /// Logs a non-200 response with its failure category distinguished —
    /// rate limited (429), server busy (503), not found (404), anything
    /// else by bare status — so field reports ("this one song shows no
    /// lyrics") can be told apart from logs alone.
    static func logHttpFailure(logTag: String, statusCode: Int, context: String) {
        let category: String

        switch statusCode {
        case 429:
            category = "rate limited (HTTP 429)"
        case 503:
            category = "server busy (HTTP 503)"
        case 404:
            category = "not found (HTTP 404)"
        default:
            category = "HTTP \(statusCode)"
        }

        writeDebugLog("[\(logTag)] \(context) failed: \(category)")
    }

    /// A translation is only adopted when it is actually a translation.
    /// Providers sometimes ship a "translation" that is the original
    /// lyrics again — most visibly an English "translation" of English
    /// lyrics, whose lines are the original lines verbatim — or one
    /// tagged with the lyrics' own language. Adopting either would make
    /// Spotify offer a translation into the language the song is
    /// already in and render the same text twice. Every translation
    /// path in this repository funnels through here, and both shapes
    /// are dropped.
    static func verifiedTranslation(
        _ translation: LyricsTranslationDto?,
        originalLines: [String]
    ) -> LyricsTranslationDto? {
        guard let translation else {
            return nil
        }

        let trimmedOriginals = originalLines.map {
            $0.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let trimmedTranslation = translation.lines.map {
            $0.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        if trimmedTranslation.count == trimmedOriginals.count,
           zip(trimmedTranslation, trimmedOriginals).allSatisfy({ $0 == $1 }) {
            writeDebugLog("[LyricsProvider] Dropped a translation identical to the original lyrics (language: \(translation.languageCode))")
            return nil
        }

        if let originalLanguage = NSLinguisticTagger.dominantLanguage(
            for: originalLines.joined(separator: "\n")
        ) {
            let translationLanguage = translation.languageCode
                .lowercased()
                .split(separator: "-")
                .first
                .map(String.init) ?? translation.languageCode.lowercased()

            if translationLanguage == originalLanguage.lowercased() {
                writeDebugLog("[LyricsProvider] Dropped a translation in the lyrics' own language (\(translation.languageCode))")
                return nil
            }
        }

        return translation
    }

    static func normalizedForMatch(_ value: String) -> String {
        value
            .strippedTrackTitle
            .lowercased()
            .removingApostrophes
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }
}

/// Parses a TTML document of the shape lrc.red serves and LiriQo
/// embeds: every `<p>` is one lyric line (all character data inside it,
/// including nested `<span>` word elements, is concatenated), each
/// carrying a line key when the document provides one (`lrc:key`), and
/// the head can hold `<translations>` — `<text for="L1">` elements keyed
/// to those same line keys, grouped per language in `<translation>`
/// elements. Only the first translation language is collected.
class LyricsTTMLParser: NSObject, XMLParserDelegate {
    private(set) var lineEntries: [(key: String?, text: String)] = []

    private var insideParagraph = false
    private var currentLineText = ""
    private var currentLineKey: String?

    private var translationsDepth = 0
    private var translationLanguageCode: String?
    private var translationLinesByKey: [String: String] = [:]
    private var insideFirstTranslation = false
    private var firstTranslationEnded = false
    private var insideTranslationText = false
    private var currentTranslationKey: String?
    private var currentTranslationText = ""

    /// The collected translation, aligned to the given line keys in
    /// order — or nil unless a language was found and EVERY key
    /// resolves. Partial coverage is rejected outright: Spotify renders
    /// translation lines positionally against the body, so a gap would
    /// silently shift every line after it.
    func translation(matchingLineKeys keys: [String?]) -> LyricsTranslationDto? {
        guard let languageCode = translationLanguageCode, !translationLinesByKey.isEmpty else {
            return nil
        }

        var lines: [String] = []

        for key in keys {
            guard let key, let text = translationLinesByKey[key] else {
                return nil
            }

            lines.append(text)
        }

        return LyricsTranslationDto(languageCode: languageCode, lines: lines)
    }

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        switch elementName {
        case "p":
            insideParagraph = true
            currentLineText = ""
            currentLineKey = attributeDict["lrc:key"]
                ?? attributeDict["itunes:key"]
                ?? attributeDict["key"]
                ?? attributeDict["xml:id"]
        case "translations":
            translationsDepth += 1
        case "translation":
            translationsDepth += 1

            if !firstTranslationEnded {
                insideFirstTranslation = true
                translationLanguageCode = attributeDict["xml:lang"]
            }
        case "text":
            if translationsDepth > 0, insideFirstTranslation, let key = attributeDict["for"] {
                insideTranslationText = true
                currentTranslationKey = key
                currentTranslationText = ""
            }
        default:
            break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if insideParagraph {
            currentLineText += string
        }

        if insideTranslationText {
            currentTranslationText += string
        }
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        switch elementName {
        case "p":
            let text = currentLineText.trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty {
                lineEntries.append((key: currentLineKey, text: text))
            }
            insideParagraph = false
            currentLineText = ""
            currentLineKey = nil
        case "translations":
            translationsDepth = max(0, translationsDepth - 1)
        case "translation":
            translationsDepth = max(0, translationsDepth - 1)

            if insideFirstTranslation {
                insideFirstTranslation = false
                firstTranslationEnded = true
            }
        case "text":
            if insideTranslationText, let key = currentTranslationKey {
                translationLinesByKey[key] = currentTranslationText
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            }
            insideTranslationText = false
            currentTranslationKey = nil
            currentTranslationText = ""
        default:
            break
        }
    }
}

extension String {
    /// lrc.red search misses results when the query contains apostrophes,
    /// so queries are sent without them (both straight and typographic).
    var removingApostrophes: String {
        self
            .replacingOccurrences(of: "'", with: "")
            .replacingOccurrences(of: "\u{2018}", with: "")
            .replacingOccurrences(of: "\u{2019}", with: "")
            .replacingOccurrences(of: "`", with: "")
            .replacingOccurrences(of: "\u{00B4}", with: "")
    }
}
