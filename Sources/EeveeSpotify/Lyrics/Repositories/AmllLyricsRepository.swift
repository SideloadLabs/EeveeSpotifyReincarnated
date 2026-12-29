import Foundation

/// Lyrics source backed by the AMLL TTML DB
class AmllLyricsRepository: LyricsRepository {
    static let shared = AmllLyricsRepository()

    private static let baseUrl = "https://raw.githubusercontent.com/amll-dev/amll-ttml-db/refs/heads/main"
    private static let providerName = "AMLL TTML DB"
    private static let providerUrl = "https://github.com/amll-dev/amll-ttml-db"

    private let session: URLSession

    /// Definitive misses are remembered for the session so replays and
    /// prefetch never re-ask a static host about the same absent file.
    private let missLock = NSLock()
    private var misses = Set<String>()

    private init() {
        session = LyricsProviderSupport.makeSession(timeout: 12)
    }

    func getLyrics(_ query: LyricsSearchQuery, options: LyricsOptions) throws -> LyricsDto {
        let trackId = query.spotifyTrackId
        writeDebugLog("[AMLL] requested \(trackId) \(query.title)")
        guard trackId.count == 22, trackId.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else {
            throw LyricsError.noSuchSong
        }

        missLock.lock()
        let knownMiss = misses.contains(trackId)
        missLock.unlock()
        if knownMiss {
            writeDebugLog("[AMLL] \(trackId) already missed this session")
            throw LyricsError.noSuchSong
        }

        var (data, status) = try LyricsProviderSupport.perform(
            "\(Self.baseUrl)/spotify-lyrics/\(trackId).ttml",
            session: session,
            logTag: "AMLL"
        )

        // Without a title, or without the index, a 404 does not mean the song is missing.
        let index = status == 404 && !query.title.isEmpty ? indexData() : nil
        if let index, let file = indexedFile(for: query, in: index) {
            (data, status) = try LyricsProviderSupport.perform(
                "\(Self.baseUrl)/raw-lyrics/\(file)", session: session, logTag: "AMLL"
            )
        }
        if status == 404 {
            if index != nil {
                missLock.lock()
                misses.insert(trackId)
                missLock.unlock()
            }
            throw LyricsError.noSuchSong
        }
        writeDebugLog("[AMLL] \(trackId) HTTP \(status), \(data.count) bytes")
        guard status == 200 else {
            LyricsProviderSupport.logHttpFailure(logTag: "AMLL", statusCode: status, context: "Lyrics for \(trackId)")
            throw LyricsError.unknownError
        }

        guard let ttml = String(data: data, encoding: .utf8), let timedLines = TTMLWordParser.parse(ttml) else {
            writeDebugLog("[AMLL] \(trackId) TTML parse failed: \(String(decoding: data.prefix(160), as: UTF8.self))")
            throw LyricsError.decodingError
        }

        let lines = timedLines.filter { !$0.isBackground }.map { LyricsLineDto(content: $0.text.lyricsNoteIfEmpty, offsetMs: $0.startMs) }
        guard lines.contains(where: { !$0.content.isEmpty }) else { throw LyricsError.noSuchSong }

        writeDebugLog("[AMLL] \(trackId) parsed \(timedLines.count) lines, \(timedLines.reduce(0) { $0 + $1.tokens.count }) words")
        let author = Self.metadataValue("ttmlAuthorGithubLogin", in: ttml)
        let dto = LyricsDto(
            lines: lines,
            timeSynced: true,
            romanization: lines.map(\.content).canBeRomanized ? .canBeRomanized : .original,
            providerCredit: Self.providerName
        )

        if let karaoke = TTMLLyricsMapping.karaoke(
            from: timedLines,
            providerName: Self.providerName,
            providerUrl: Self.providerUrl,
            uploaderName: author,
            uploaderUrl: author.flatMap { URL(string: "https://github.com/\($0)") }?.absoluteString
        ) {
            TTMLLyricsMapping.deliver(karaoke, trackId: trackId)
        }

        return dto
    }

    /// Value of `<amll:meta key="..." value="..."/>`. Restricted to
    /// plain login characters because it ends up in a URL.
    private func indexData() -> Data? {
        let folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let file = folder.appendingPathComponent("eevee-amll-index.jsonl")
        let modified = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.modificationDate] as? Date
        if let modified, Date().timeIntervalSince(modified) < 86_400, let cached = try? Data(contentsOf: file) {
            return cached
        }
        guard let (data, status) = try? LyricsProviderSupport.perform(
            "\(Self.baseUrl)/metadata/raw-lyrics-index.jsonl", session: session, logTag: "AMLL"
        ), status == 200 else {
            return try? Data(contentsOf: file)
        }
        try? data.write(to: file, options: .atomic)
        return data
    }

    private func indexedFile(for query: LyricsSearchQuery, in data: Data) -> String? {
        guard let text = String(data: data, encoding: .utf8) else { return nil }
        let title = query.title.strippedTrackTitle
        let wantedTitle = LyricsProviderSupport.normalizedForMatch(title)
        let wantedArtist = LyricsProviderSupport.normalizedForMatch(NeteaseLyricsRepository.firstArtist(query.primaryArtist))
        let isrc = query.isrc ?? ""
        var found: String?
        text.enumerateLines { line, stop in
            let isrcHit = !isrc.isEmpty && line.contains(isrc)
            guard isrcHit || line.range(of: title, options: .caseInsensitive) != nil,
                  let entry = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                  let pairs = entry["metadata"] as? [[Any]],
                  let file = entry["rawLyricFile"] as? String,
                  file.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "." }) else { return }
            var metadata: [String: [String]] = [:]
            for pair in pairs where pair.count == 2 {
                if let key = pair[0] as? String, let values = pair[1] as? [String] { metadata[key] = values }
            }
            let titleHit = (metadata["musicName"] ?? []).contains {
                LyricsProviderSupport.normalizedForMatch($0) == wantedTitle
                    && LyricsMatchVerification.versionsAgree($0, query.title)
            }
            let artistHit = (metadata["artists"] ?? []).contains { LyricsProviderSupport.normalizedForMatch($0) == wantedArtist }
            if isrcHit || (titleHit && artistHit) {
                found = file
                stop = true
            }
        }
        return found
    }

    static func metadataValue(_ key: String, in ttml: String) -> String? {
        let pattern = "<amll:meta key=\"\(key)\" value=\"([A-Za-z0-9_.-]+)\""
        guard let range = ttml.range(of: pattern, options: .regularExpression) else { return nil }
        let match = String(ttml[range])
        guard let valueStart = match.range(of: "value=\"")?.upperBound else { return nil }
        let value = match[valueStart...].dropLast()
        return value.isEmpty ? nil : String(value)
    }
}
