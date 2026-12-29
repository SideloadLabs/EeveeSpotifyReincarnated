import Foundation

/// Lyrics source backed by Unison
class UnisonLyricsRepository: LyricsRepository {
    static let shared = UnisonLyricsRepository()

    private static let baseUrl = "https://unison.betterlyrics.org"
    private static let providerName = "Unison"

    private let session: URLSession

    private init() {
        session = LyricsProviderSupport.makeSession(timeout: 12)
    }

    // MARK: - LyricsRepository

    func getLyrics(_ query: LyricsSearchQuery, options: LyricsOptions) throws -> LyricsDto {
        guard !query.title.isEmpty, !query.primaryArtist.isEmpty else {
            throw LyricsError.noSuchSong
        }

        // `GET /lyrics` tries the ISRC first and falls back to
        // song + artist when both are given, so one request covers both.
        var items = [
            URLQueryItem(name: "song", value: query.title.strippedTrackTitle),
            URLQueryItem(name: "artist", value: query.primaryArtist)
        ]
        if let isrc = query.isrc, !isrc.isEmpty {
            items.insert(URLQueryItem(name: "isrc", value: isrc), at: 0)
        }
        if let duration = query.durationSeconds, duration > 0 {
            items.append(URLQueryItem(name: "duration", value: String(duration)))
        }

        var components = URLComponents(string: Self.baseUrl + "/lyrics")
        components?.queryItems = items
        guard let url = components?.url?.absoluteString else {
            throw LyricsError.decodingError
        }

        var (data, status) = try LyricsProviderSupport.perform(url, session: session, logTag: "Unison")

        let first = NeteaseLyricsRepository.firstArtist(query.primaryArtist)
        if status == 404, first != query.primaryArtist {
            components?.queryItems = items.map { $0.name == "artist" ? URLQueryItem(name: "artist", value: first) : $0 }
            if let retry = components?.url?.absoluteString {
                (data, status) = try LyricsProviderSupport.perform(retry, session: session, logTag: "Unison")
            }
        }

        if status == 404 { throw LyricsError.noSuchSong }
        guard status == 200 else {
            LyricsProviderSupport.logHttpFailure(logTag: "Unison", statusCode: status, context: "Lyrics for \(query.title)")
            throw status >= 500 ? LyricsError.unknownError : LyricsError.noSuchSong
        }

        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              root["success"] as? Bool == true,
              let entry = root["data"] as? [String: Any],
              let body = entry["lyrics"] as? String, !body.isEmpty else {
            throw LyricsError.noSuchSong
        }

        // The server matches loosely (any shared credited name), so
        // refuse an answer whose title is plainly another song's.
        if let song = entry["song"] as? String, !Self.titlesAgree(song, query.title) {
            writeDebugLog("[Unison] Rejected \(song) for \(query.title)")
            throw LyricsError.noSuchSong
        }

        let syncType = (entry["syncType"] as? String) ?? ""
        let format = (entry["format"] as? String) ?? ""
        let videoId = entry["videoId"] as? String
        let submitter = entry["submitter"] as? [String: Any]
        let submitterName = (submitter?["displayName"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let submitterKey = submitter?["keyId"] as? String

        var timedLines: [TTMLWordParser.Line] = []
        var plainLines: [String] = []
        var timeSynced = true

        let trimmedBody = body.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{FEFF}")))

        if trimmedBody.hasPrefix("<") {
            guard let parsed = TTMLWordParser.parse(trimmedBody) else {
                writeDebugLog("[Unison] TTML parse failed, format=\(format), head=\(trimmedBody.prefix(160))")
                throw LyricsError.decodingError
            }
            timedLines = parsed
        } else if syncType == "plain" || format == "plain" {
            plainLines = body.components(separatedBy: .newlines)
            timeSynced = false
        } else {
            timedLines = Self.parseLrc(body)
            if timedLines.isEmpty {
                plainLines = body.components(separatedBy: .newlines)
                timeSynced = false
            }
        }

        var lines: [LyricsLineDto] = []
        if timeSynced {
            lines = timedLines.filter { !$0.isBackground }.map { LyricsLineDto(content: $0.text.lyricsNoteIfEmpty, offsetMs: $0.startMs) }
        } else {
            lines = plainLines
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .map { LyricsLineDto(content: $0, offsetMs: nil) }
        }
        guard lines.contains(where: { !$0.content.isEmpty }) else { throw LyricsError.noSuchSong }

        let credit = submitterName.map { "\(Self.providerName) (\($0))" } ?? Self.providerName
        let dto = LyricsDto(
            lines: lines,
            timeSynced: timeSynced,
            romanization: lines.map(\.content).canBeRomanized ? .canBeRomanized : .original,
            providerCredit: credit
        )

        if let karaoke = TTMLLyricsMapping.karaoke(
            from: timedLines,
            providerName: Self.providerName,
            providerUrl: videoId.flatMap { URL(string: "\(Self.baseUrl)/song/\($0)") }?.absoluteString,
            uploaderName: submitterName,
            uploaderUrl: submitterKey.flatMap { URL(string: "\(Self.baseUrl)/curator/\($0)") }?.absoluteString
        ) {
            TTMLLyricsMapping.deliver(karaoke, trackId: query.spotifyTrackId)
        }

        return dto
    }

    // MARK: - Parsing (pure, no network)

    /// `[mm:ss.xx]text` lines, one entry per timestamp; metadata tags
    /// such as `[ar:...]` and enhanced-LRC `<mm:ss.xx>` word tags are dropped.
    static func parseLrc(_ text: String) -> [TTMLWordParser.Line] {
        var entries: [TTMLWordParser.Line] = []
        for rawLine in text.components(separatedBy: .newlines) {
            var rest = Substring(rawLine)
            var stamps: [Int] = []
            while rest.hasPrefix("["), let close = rest.firstIndex(of: "]") {
                let inner = rest[rest.index(after: rest.startIndex)..<close]
                guard let ms = TTMLWordParser.milliseconds(from: String(inner)),
                      inner.first?.isNumber == true else { break }
                stamps.append(ms)
                rest = rest[rest.index(after: close)...]
            }
            guard !stamps.isEmpty else { continue }
            let content = String(rest)
                .replacingOccurrences(of: "<[0-9:.]+>", with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespaces)
            for stamp in stamps {
                entries.append(TTMLWordParser.Line(directText: content, startMs: stamp, endMs: stamp))
            }
        }
        return entries.sorted { $0.startMs < $1.startMs }
    }

    static func titlesAgree(_ served: String, _ requested: String) -> Bool {
        guard LyricsMatchVerification.versionsAgree(served, requested) else { return false }
        let a = LyricsProviderSupport.normalizedForMatch(served)
        let b = LyricsProviderSupport.normalizedForMatch(requested)
        guard !a.isEmpty, !b.isEmpty else { return true }
        return a == b || a.contains(b) || b.contains(a)
    }
}
