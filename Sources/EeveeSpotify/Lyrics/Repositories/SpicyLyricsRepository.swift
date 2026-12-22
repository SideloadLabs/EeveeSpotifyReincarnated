import Foundation

class SpicyLyricsRepository: LyricsRepository {

    static let shared = SpicyLyricsRepository()
    private init() {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest  = 15
        config.timeoutIntervalForResource = 15
        config.allowsExpensiveNetworkAccess   = true
        config.allowsConstrainedNetworkAccess = true
        config.waitsForConnectivity = false
        self.session = URLSession(configuration: config)
    }

    private let session: URLSession

    private static let apiUrl = "https://api.spicylyrics.org/v1/lyrics/"

    // MARK: - Network

    // 503 means the lyrics are still being generated.
    private static let queuedRetryDelays: [TimeInterval] = {
        (0 ..< 5).map { attempt in min(10.0, 2.0 * pow(1.5, Double(attempt))) }
    }()

    private func performQuery(trackId: String, apiKey: String) throws -> (Data, Int) {
        for (attempt, delay) in ([0.0] + SpicyLyricsRepository.queuedRetryDelays).enumerated() {
            if delay > 0 {
                eeveeLog("[EeveeSpotify][SpicyLyrics] %@ queued (503), retrying in %.1fs (attempt %d)", trackId, delay, attempt + 1)
                Thread.sleep(forTimeInterval: delay)
            }
            let (data, httpStatus) = try performRequest(trackId: trackId, apiKey: apiKey)
            if httpStatus != 503 { return (data, httpStatus) }
        }
        eeveeLog("[EeveeSpotify][SpicyLyrics] %@ still queued after all retries", trackId)
        throw LyricsError.noSuchSong
    }

    private func performRequest(trackId: String, apiKey: String) throws -> (Data, Int) {
        guard let url = URL(string: SpicyLyricsRepository.apiUrl + trackId) else {
            throw LyricsError.decodingError
        }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("EeveeSpotify", forHTTPHeaderField: "User-Agent")

        let semaphore = DispatchSemaphore(value: 0)
        var responseData: Data?
        var responseStatus = 0
        var responseError: Error?

        let task = session.dataTask(with: request) { data, response, error in
            responseData = data
            responseStatus = (response as? HTTPURLResponse)?.statusCode ?? 0
            responseError = error
            semaphore.signal()
        }
        try LyricsDownloadHTTP.start(task)

        // Bounded wait (audit P4): 15s is this session's own
        // request/resource timeout, so any response the session would
        // deliver still arrives; only a completion that never fires is
        // cut, and the no-data path below throws as before.
        try LyricsDownloadHTTP.wait(semaphore, task: task, accepting: [401, 403, 404], timeout: 15, onTimeout: .cancelAndReturn)

        if let error = responseError {
            eeveeLog("[EeveeSpotify][SpicyLyrics] %@ network error: %@", trackId, String(describing: error))
            throw error
        }
        guard let data = responseData else {
            eeveeLog("[EeveeSpotify][SpicyLyrics] %@ returned no data", trackId)
            throw LyricsError.decodingError
        }
        return (data, responseStatus)
    }

    // MARK: - Parse

    private func parseLyricsData(
        _ data: Data,
        httpStatus: Int,
        trackId: String,
        query: LyricsSearchQuery,
        options: LyricsOptions,
        start: CFAbsoluteTime,
        uncensorCache: LyricsUncensorFill.CandidateCache?
    ) throws -> LyricsDto {
        switch httpStatus {
        case 200:
            break
        case 401, 403:
            eeveeLog("[EeveeSpotify][SpicyLyrics] %@ key rejected (HTTP %d)", trackId, httpStatus)
            throw LyricsError.invalidSpicyKey
        case 404:
            eeveeLog("[EeveeSpotify][SpicyLyrics] %@: HTTP 404, no lyrics (%.0f ms)", trackId, (CFAbsoluteTimeGetCurrent() - start) * 1000)
            throw LyricsError.noSuchSong
        case 429:
            // A rate limit is not a missing song (audit D1): surface
            // the typed error so playback/prefetch cooldowns engage.
            eeveeLog("[EeveeSpotify][SpicyLyrics] %@ rate limited (HTTP 429)", trackId)
            throw LyricsRequestLimitError()
        default:
            let rawBody = String(data: data, encoding: .utf8).map { String($0.prefix(200)) } ?? "<non-utf8 \(data.count) bytes>"
            eeveeLog("[EeveeSpotify][SpicyLyrics] %@ unexpected HTTP %d: %@", trackId, httpStatus, rawBody)
            throw LyricsError.noSuchSong
        }

        guard let json = try? JSONSerialization.jsonObject(with: data) else {
            eeveeLog("[EeveeSpotify][SpicyLyrics] %@ invalid JSON", trackId)
            throw LyricsError.decodingError
        }

        let root = SpicyLyricsJSON((json as? [String: Any])?["Body"] ?? json)

        // The response names the recording's ISRC (documented
        // `ids.isrc`, at the response's top level or inside Body);
        // keep it for later resolutions of this track (audit SP-4).
        let idsNode = SpicyLyricsJSON(json)["ids"] ?? root["ids"]
        if let isrc = idsNode?["isrc"]?.stringValue, !isrc.isEmpty {
            learnCapturedTrackIsrc(trackId: trackId, isrc: isrc)
        }

        guard let type = root["Type"]?.stringValue else {
            eeveeLog("[EeveeSpotify][SpicyLyrics] %@ missing Type", trackId)
            throw LyricsError.decodingError
        }

        let dto: LyricsDto
        switch type {
        case "Syllable": dto = parseSyllableLyrics(root, trackId: trackId, query: query, options: options, uncensorCache: uncensorCache)
        case "Line":     dto = parseLineLyrics(root, trackId: trackId, query: query, options: options, uncensorCache: uncensorCache)
        case "Static":   dto = parseStaticLyrics(root)
        default:
            eeveeLog("[EeveeSpotify][SpicyLyrics] %@ unknown type '%@'", trackId, type)
            throw LyricsError.decodingError
        }
        eeveeLog("[EeveeSpotify][SpicyLyrics] %@: HTTP %d, %@, %d lines (%.0f ms)",
                 trackId, httpStatus, type, dto.lines.count, (CFAbsoluteTimeGetCurrent() - start) * 1000)
        return dto
    }

    private static func safeMs(fromSeconds seconds: Double?) -> Int? {
        guard let seconds, seconds.isFinite else { return nil }
        let ms = seconds * 1000.0
        guard ms.isFinite else { return nil }
        return Int(max(0.0, min(ms, Double(Int32.max))))
    }

    // MARK: Syllable lyrics

    private func parseSyllableLyrics(
        _ root: SpicyLyricsJSON,
        trackId: String,
        query: LyricsSearchQuery,
        options: LyricsOptions,
        uncensorCache: LyricsUncensorFill.CandidateCache?
    ) -> LyricsDto {
        guard let content = root["Content"]?.arrayValue else { return emptyDto() }

        // One parsed Vocal line, in both scripts when the payload
        // carries a transliteration for it. The transliteration is
        // only ever adopted whole (see below), so both forms are
        // collected first and the choice is made once per song.
        struct ParsedLine {
            var text: String
            var transliteratedText: String?
            var syllables: [KaraokeSyllableDto]
            var transliteratedSyllables: [KaraokeSyllableDto]?
            var startMs: Int
            var endMs: Int
            var isOpposite: Bool = false
            var background: [KaraokeLineDto] = []
        }

        var parsed: [ParsedLine] = []

        for entry in content {
            guard entry["Type"]?.stringValue == "Vocal",
                  let lead = entry["Lead"] else { continue }

            let lineText: String
            var karaokeSyllables = [KaraokeSyllableDto]()
            var transliteratedSyllables: [KaraokeSyllableDto]? = nil
            var transliteratedText: String? = nil

            if let syllables = lead["Syllables"]?.arrayValue, !syllables.isEmpty {
                karaokeSyllables = SpicyLyricsRepository.syllables(
                    syllables, lineText: lead["Text"]?.stringValue
                )
                lineText = karaokeSyllables.plainText

                // Syllable-level transliteration counts only when
                // every syllable carries one; a partial set would mix
                // scripts inside a single line. A syllabled line does
                // not fall back to the Lead-level text: its karaoke
                // syllables would stay in the original script while
                // the line text changed, and the two must agree.
                let transliterated = SpicyLyricsRepository.transliteratedSyllables(
                    syllables, lineText: lead["TransliteratedText"]?.stringValue
                )
                if transliterated.count == syllables.count {
                    transliteratedSyllables = transliterated
                    transliteratedText = transliterated.plainText
                }
            } else if let text = lead["Text"]?.stringValue {
                lineText = text

                if let leadTransliteration = lead["TransliteratedText"]?.stringValue, !leadTransliteration.isEmpty {
                    transliteratedText = leadTransliteration
                }
            } else {
                continue
            }

            let lineStartMs = SpicyLyricsRepository.safeMs(fromSeconds: lead["StartTime"]?.doubleValue) ?? 0
            let lineEndMs   = SpicyLyricsRepository.safeMs(fromSeconds: lead["EndTime"]?.doubleValue)
                ?? karaokeSyllables.last?.endMs
                ?? lineStartMs

            parsed.append(ParsedLine(
                text: lineText,
                transliteratedText: transliteratedText,
                syllables: karaokeSyllables,
                transliteratedSyllables: transliteratedSyllables,
                startMs: lineStartMs,
                endMs: lineEndMs,
                isOpposite: SpicyLyricsRepository.isOppositeAligned(entry),
                background: SpicyLyricsRepository.backgroundLines(
                    entry, isOpposite: SpicyLyricsRepository.isOppositeAligned(entry)
                )
            ))
        }

        // The transliteration becomes the served text only when
        // romanization is requested AND every line has one: adopting
        // it per-line would mix scripts across the song, and serving
        // it unrequested would change the text nobody asked to change.
        // Until now the DTO merely claimed `.romanized` whenever the
        // payload said transliterations exist, while the body stayed
        // in the original script — the claim and the content disagreed
        // (audit SP-3), and the claim also suppressed the local
        // romanizer, which only runs for `.canBeRomanized`.
        let adoptTransliteration = options.romanization && !parsed.isEmpty
            && parsed.allSatisfy { $0.transliteratedText != nil }

        var lines        = [LyricsLineDto]()
        var karaokeLines = [KaraokeLineDto]()
        var backgroundAfterLead = [Int: [KaraokeLineDto]]()

        for line in parsed {
            let servedText = adoptTransliteration ? line.transliteratedText! : line.text
            let servedSyllables = adoptTransliteration ? (line.transliteratedSyllables ?? line.syllables) : line.syllables

            lines.append(LyricsLineDto(content: servedText.lyricsNoteIfEmpty, offsetMs: line.startMs))

            if !servedSyllables.isEmpty {
                karaokeLines.append(KaraokeLineDto(
                    syllables: servedSyllables,
                    startMs: line.startMs,
                    endMs: line.endMs,
                    isOpposite: line.isOpposite
                ))
                if !line.background.isEmpty {
                    backgroundAfterLead[karaokeLines.count - 1] = line.background
                }
            }
        }

        let romanization: LyricsRomanizationStatus = adoptTransliteration
            ? .romanized
            : (lines.map(\.content).canBeRomanized ? .canBeRomanized : .original)

        if !karaokeLines.isEmpty {
            let songWriters = root["SongWriters"]?.arrayValue?.compactMap { $0.stringValue } ?? []
            let attribution = root["UploadAttribution"]

            let filledKaraokeLines = LyricsUncensorFill.fillKaraoke(
                lines: karaokeLines,
                query: query,
                options: options,
                cache: uncensorCache
            )
            let normalizedKaraokeLines = SpicyLyricsRepository.normalizeMonotonicTiming(filledKaraokeLines)

            let karaoke = KaraokeLyricsDto(
                lines: normalizedKaraokeLines,
                songWriters: songWriters,
                providerCode: root["source"]?.stringValue,
                uploaderName: attribution?["Uploader"]?["username"]?.stringValue,
                uploaderUrl: attribution?["Uploader"]?["url"]?.stringValue,
                makerName: attribution?["Maker"]?["username"]?.stringValue,
                makerUrl: attribution?["Maker"]?["url"]?.stringValue
            )
            // A download saves the custom view's lyrics with its text; playback records them in
            // the karaoke store for the harvest — recorded, not published: the display slot is
            // written only by the delivery paths, never as a parse side effect (audit2 A-1).
            if LyricsDownloadHTTP.isDownloading {
                LyricsDownloadHTTP.downloadedKaraoke = karaoke
            } else {
                KaraokeLyricsStore.shared.recordParsed(trackId: trackId, lyrics: karaoke)
            }
        }

        return LyricsDto(
            lines: lines,
            timeSynced: true,
            romanization: romanization,
            providerCredit: SpicyLyricsRepository.providerCredit(root)
        )
    }

    // Source timing sometimes overlaps across lines; clamp so the highlight never runs out of order.
    private static func normalizeMonotonicTiming(_ lines: [KaraokeLineDto]) -> [KaraokeLineDto] {
        var result = lines
        var previousEndMs = Int.min
        for lineIndex in result.indices {
            for syllableIndex in result[lineIndex].syllables.indices {
                var syllable = result[lineIndex].syllables[syllableIndex]
                if syllable.startMs < previousEndMs {
                    syllable.startMs = previousEndMs
                }
                if syllable.endMs < syllable.startMs {
                    syllable.endMs = syllable.startMs
                }
                previousEndMs = syllable.endMs
                result[lineIndex].syllables[syllableIndex] = syllable
            }
        }
        return result
    }

    // MARK: Line lyrics

    private func parseLineLyrics(
        _ root: SpicyLyricsJSON,
        trackId: String,
        query: LyricsSearchQuery,
        options: LyricsOptions,
        uncensorCache: LyricsUncensorFill.CandidateCache?
    ) -> LyricsDto {
        guard let content = root["Content"]?.arrayValue else { return emptyDto() }

        // Collected first, like the Syllable path: the Lead-level
        // transliteration is adopted only when romanization is
        // requested and every Vocal line carries one (audit SP-3).
        var collected: [(text: String, transliteratedText: String?, startMs: Int?, endMs: Int?, isOpposite: Bool)] = []

        for entry in content {
            guard entry["Type"]?.stringValue == "Vocal" else { continue }
            let text      = SpicyLyricsRepository.leadText(entry)
            let startTime = entry["Lead"]?["StartTime"]?.doubleValue ?? entry["StartTime"]?.doubleValue
            let endTime   = entry["Lead"]?["EndTime"]?.doubleValue ?? entry["EndTime"]?.doubleValue
            let transliteration = entry["Lead"]?["TransliteratedText"]?.stringValue
            collected.append((
                text: text,
                transliteratedText: (transliteration?.isEmpty == false) ? transliteration : nil,
                startMs: SpicyLyricsRepository.safeMs(fromSeconds: startTime),
                endMs: SpicyLyricsRepository.safeMs(fromSeconds: endTime),
                isOpposite: SpicyLyricsRepository.isOppositeAligned(entry)
            ))
        }

        let adoptTransliteration = options.romanization && !collected.isEmpty
            && collected.allSatisfy { $0.transliteratedText != nil }

        var lines        = [LyricsLineDto]()
        var karaokeLines = [KaraokeLineDto]()

        for entry in collected {
            let text = adoptTransliteration ? entry.transliteratedText! : entry.text
            lines.append(LyricsLineDto(content: text.lyricsNoteIfEmpty, offsetMs: entry.startMs))

            // Line-synced songs still get the custom lyrics view: every word lights up with its line.
            guard let lineStartMs = entry.startMs, !text.isEmpty else { continue }
            let words = text.split(separator: " ", omittingEmptySubsequences: true)
            guard !words.isEmpty else { continue }

            let lineEndMs = max(entry.endMs ?? lineStartMs, lineStartMs)
            karaokeLines.append(KaraokeLineDto(
                syllables: words.map {
                    KaraokeSyllableDto(text: String($0), startMs: lineStartMs, endMs: lineStartMs, isPartOfWord: false)
                },
                startMs: lineStartMs,
                endMs: lineEndMs,
                isOpposite: entry.isOpposite
            ))
        }

        let romanization: LyricsRomanizationStatus = adoptTransliteration
            ? .romanized
            : (lines.map(\.content).canBeRomanized ? .canBeRomanized : .original)

        if !karaokeLines.isEmpty {
            let attribution = root["UploadAttribution"]
            let filledKaraokeLines = LyricsUncensorFill.fillKaraoke(
                lines: karaokeLines,
                query: query,
                options: options,
                cache: uncensorCache
            )

            let karaoke = KaraokeLyricsDto(
                lines: SpicyLyricsRepository.weavingBackground(
                    backgroundAfterLead,
                    into: SpicyLyricsRepository.normalizeMonotonicTiming(filledKaraokeLines)
                ),
                songWriters: root["SongWriters"]?.arrayValue?.compactMap { $0.stringValue } ?? [],
                providerCode: root["source"]?.stringValue,
                uploaderName: attribution?["Uploader"]?["username"]?.stringValue,
                uploaderUrl: attribution?["Uploader"]?["url"]?.stringValue,
                makerName: attribution?["Maker"]?["username"]?.stringValue,
                makerUrl: attribution?["Maker"]?["url"]?.stringValue
            )
            // A download saves the custom view's lyrics with its text; playback records them in
            // the karaoke store for the harvest — recorded, not published: the display slot is
            // written only by the delivery paths, never as a parse side effect (audit2 A-1).
            if LyricsDownloadHTTP.isDownloading {
                LyricsDownloadHTTP.downloadedKaraoke = karaoke
            } else {
                KaraokeLyricsStore.shared.recordParsed(trackId: trackId, lyrics: karaoke)
            }
        }

        return LyricsDto(
            lines: lines,
            timeSynced: true,
            romanization: romanization,
            providerCredit: SpicyLyricsRepository.providerCredit(root)
        )
    }

    // MARK: Static lyrics

    private func parseStaticLyrics(_ root: SpicyLyricsJSON) -> LyricsDto {
        let texts: [String]
        if let rawLines = root["Lines"]?.arrayValue {
            texts = rawLines.compactMap { $0["Text"]?.stringValue }
        } else {
            texts = (root["Content"]?.arrayValue ?? [])
                .filter { $0["Type"]?.stringValue == "Vocal" }
                .map { SpicyLyricsRepository.leadText($0) }
        }
        let lines = texts.map { LyricsLineDto(content: $0.lyricsNoteIfEmpty, offsetMs: nil) }
        let romanization: LyricsRomanizationStatus = lines.map(\.content).canBeRomanized
            ? .canBeRomanized : .original
        return LyricsDto(
            lines: lines,
            timeSynced: false,
            romanization: romanization,
            providerCredit: SpicyLyricsRepository.providerCredit(root)
        )
    }

    private static func leadText(_ entry: SpicyLyricsJSON) -> String {
        if let text = entry["Lead"]?["Text"]?.stringValue ?? entry["Text"]?.stringValue {
            return text
        }
        return syllables(entry["Lead"]?["Syllables"]?.arrayValue ?? []).plainText
    }

    private static func syllables(_ raw: [SpicyLyricsJSON], lineText: String? = nil) -> [KaraokeSyllableDto] {
        raw.compactMap { syllable -> KaraokeSyllableDto? in
            guard let text = syllable["Text"]?.stringValue else { return nil }
            let startMs = safeMs(fromSeconds: syllable["StartTime"]?.doubleValue) ?? 0
            return KaraokeSyllableDto(
                text: text,
                startMs: startMs,
                endMs: safeMs(fromSeconds: syllable["EndTime"]?.doubleValue) ?? startMs,
                isPartOfWord: syllable["IsPartOfWord"]?.boolValue ?? false
            )
        }.repairingUniformWordFlags(lineText: lineText)
    }

    /// The same syllables with their transliterated text, for the
    /// lines whose payload carries one for every syllable (the
    /// caller compares counts; a syllable without one drops out here
    /// and disqualifies its line).
    private static func transliteratedSyllables(_ raw: [SpicyLyricsJSON], lineText: String? = nil) -> [KaraokeSyllableDto] {
        raw.compactMap { syllable -> KaraokeSyllableDto? in
            guard let text = syllable["TransliteratedText"]?.stringValue, !text.isEmpty else { return nil }
            let startMs = safeMs(fromSeconds: syllable["StartTime"]?.doubleValue) ?? 0
            return KaraokeSyllableDto(
                text: text,
                startMs: startMs,
                endMs: safeMs(fromSeconds: syllable["EndTime"]?.doubleValue) ?? startMs,
                isPartOfWord: syllable["IsPartOfWord"]?.boolValue ?? false
            )
        }.repairingUniformWordFlags(lineText: lineText)
    }

    private func emptyDto() -> LyricsDto {
        LyricsDto(lines: [], timeSynced: false, romanization: .original)
    }

    // MARK: Attribution

    static let providerName = "Spicy Lyrics"

    private static func providerCredit(_ root: SpicyLyricsJSON) -> String? {
        guard let code = root["source"]?.stringValue, !code.isEmpty else { return nil }
        var parts = [providerName]
        if code == "spicy_lyrics" {
            let attribution = root["UploadAttribution"]
            if let maker = attribution?["Maker"]?["username"]?.stringValue, !maker.isEmpty {
                parts.append("\("lyrics_made_by".localized) \(maker)")
            }
            if let uploader = attribution?["Uploader"]?["username"]?.stringValue, !uploader.isEmpty {
                parts.append("\("lyrics_uploaded_by".localized) \(uploader)")
            }
        }
        return parts.joined(separator: " · ")
    }

    // MARK: - LyricsRepository

    func getLyrics(_ query: LyricsSearchQuery, options: LyricsOptions) throws -> LyricsDto {
        let trackId = query.spotifyTrackId
        guard trackId.range(of: "^[A-Za-z0-9]{22}$", options: .regularExpression) != nil else {
            eeveeLog("[EeveeSpotify][SpicyLyrics] Not a Spotify track id: '%@'", trackId)
            throw LyricsError.noSuchSong
        }

        let start = CFAbsoluteTimeGetCurrent()
        let apiKey = UserDefaults.effectiveSpicyLyricsApiKey
        let (data, httpStatus) = try performQuery(trackId: trackId, apiKey: apiKey)
        let uncensorCache = LyricsUncensorFill.CandidateCache()
        var dto = try parseLyricsData(
            data,
            httpStatus: httpStatus,
            trackId: trackId,
            query: query,
            options: options,
            start: start,
            uncensorCache: uncensorCache
        )

        let filledContents = LyricsUncensorFill.fill(
            lines: dto.lines.map(\.content),
            query: query,
            options: options,
            cache: uncensorCache
        )
        for (index, content) in filledContents.enumerated() where index < dto.lines.count {
            dto.lines[index].content = content
        }
        return dto
    }
}

private extension Array where Element == KaraokeSyllableDto {
    func repairingUniformWordFlags(lineText: String?) -> [KaraokeSyllableDto] {
        guard count > 1, allSatisfy({ !$0.isPartOfWord }),
              let lineText, !lineText.isEmpty else { return self }
        let lineWords = lineText.split(whereSeparator: { $0.isWhitespace }).count
        let units = filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }.count
        guard lineWords < units else { return self }
        return markingWordBoundaries(lineText: lineText)
    }
}

extension SpicyLyricsRepository {
    static func isOppositeAligned(_ entry: SpicyLyricsJSON) -> Bool {
        entry["OppositeAligned"]?.boolValue
            ?? entry["Lead"]?["OppositeAligned"]?.boolValue
            ?? false
    }
}

extension SpicyLyricsRepository {
    static func backgroundLines(_ entry: SpicyLyricsJSON, isOpposite: Bool) -> [KaraokeLineDto] {
        guard let items = entry["Background"]?.arrayValue else { return [] }
        return items.compactMap { item in
            guard let raw = item["Syllables"]?.arrayValue, !raw.isEmpty else { return nil }
            let parsedSyllables = Self.syllables(raw, lineText: item["Text"]?.stringValue)
            guard let first = parsedSyllables.first, let last = parsedSyllables.last,
                  !parsedSyllables.plainText.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
            let start = Self.safeMs(fromSeconds: item["StartTime"]?.doubleValue) ?? first.startMs
            let end = Self.safeMs(fromSeconds: item["EndTime"]?.doubleValue) ?? last.endMs
            return KaraokeLineDto(
                syllables: parsedSyllables, startMs: start, endMs: max(end, start),
                isOpposite: isOpposite, isBackground: true
            )
        }
    }

    static func weavingBackground(
        _ background: [Int: [KaraokeLineDto]],
        into leads: [KaraokeLineDto]
    ) -> [KaraokeLineDto] {
        guard !background.isEmpty,
              let highest = background.keys.max(), highest < leads.count else { return leads }
        var result: [KaraokeLineDto] = []
        for (index, lead) in leads.enumerated() {
            result.append(lead)
            result.append(contentsOf: background[index] ?? [])
        }
        return result
    }
}
