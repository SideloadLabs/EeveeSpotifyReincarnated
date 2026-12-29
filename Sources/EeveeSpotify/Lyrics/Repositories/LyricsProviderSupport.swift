import Foundation

/// Plumbing shared by the lrc.red and LiriQo lyrics repositories (`LrcRedLyricsRepository` and
/// `LiriQoLyricsRepository`): the identifying User-Agent both providers are asked to send.
enum LyricsProviderSupport {
    /// lrc.red's terms require an identifying User-Agent; LiriQo receives the same one so both providers can
    /// tell this client apart from generic traffic.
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
        logTag: String,
        headers: [String: String] = [:]
    ) throws -> (Data, Int) {
        guard let url = URL(string: stringUrl) else {
            throw LyricsError.decodingError
        }

        var request = URLRequest(url: url)
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        for (field, value) in headers {
            request.setValue(value, forHTTPHeaderField: field)
        }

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

        // A 429 is a rate limit in every context (audit D1): convert it here, at the one choke point both
        // repositories share.
        if statusCode == 429 {
            writeDebugLog("[\(logTag)] \(stringUrl) -> rate limited (HTTP 429)")
            throw LyricsRequestLimitError()
        }

        writeDebugLog("[\(logTag)] \(stringUrl) -> \(data.count) bytes (HTTP \(statusCode))")
        return (data, statusCode)
    }

    /// Logs a non-200 response with its failure category distinguished — rate limited (429), server busy
    /// (503), not found (404), anything else by bare status — so field reports.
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

/// Parses a TTML document of the shape lrc.red serves and LiriQo embeds: every `<p>` is one lyric line (all
/// character data inside it, including nested `<span>` word elements, is concatenated).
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

    /// The collected translation, aligned to the given line keys in order — or nil unless a language was
    /// found and EVERY key resolves.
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
        // Not a switch: `~=` on two strings is a regex search here, so "translations" would also take "translation".
        if elementName == "p" {
            insideParagraph = true
            currentLineText = ""
            currentLineKey = attributeDict["lrc:key"]
                ?? attributeDict["itunes:key"]
                ?? attributeDict["key"]
                ?? attributeDict["xml:id"]
        } else if elementName == "translations" {
            translationsDepth += 1
        } else if elementName == "translation" {
            translationsDepth += 1

            if !firstTranslationEnded {
                insideFirstTranslation = true
                translationLanguageCode = attributeDict["xml:lang"]
            }
        } else if elementName == "text" {
            if translationsDepth > 0, insideFirstTranslation, let key = attributeDict["for"] {
                insideTranslationText = true
                currentTranslationKey = key
                currentTranslationText = ""
            }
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
        if elementName == "p" {
            let text = currentLineText.trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty {
                lineEntries.append((key: currentLineKey, text: text))
            }
            insideParagraph = false
            currentLineText = ""
            currentLineKey = nil
        } else if elementName == "translations" {
            translationsDepth = max(0, translationsDepth - 1)
        } else if elementName == "translation" {
            translationsDepth = max(0, translationsDepth - 1)

            if insideFirstTranslation {
                insideFirstTranslation = false
                firstTranslationEnded = true
            }
        } else if elementName == "text" {
            if insideTranslationText, let key = currentTranslationKey {
                translationLinesByKey[key] = currentTranslationText
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            }
            insideTranslationText = false
            currentTranslationKey = nil
            currentTranslationText = ""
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
