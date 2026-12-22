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
        guard trackId.count == 22, trackId.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else {
            throw LyricsError.noSuchSong
        }

        missLock.lock()
        let knownMiss = misses.contains(trackId)
        missLock.unlock()
        if knownMiss { throw LyricsError.noSuchSong }

        let (data, status) = try LyricsProviderSupport.perform(
            "\(Self.baseUrl)/spotify-lyrics/\(trackId).ttml",
            session: session,
            logTag: "AMLL"
        )

        if status == 404 {
            missLock.lock()
            misses.insert(trackId)
            missLock.unlock()
            throw LyricsError.noSuchSong
        }
        guard status == 200 else {
            LyricsProviderSupport.logHttpFailure(logTag: "AMLL", statusCode: status, context: "Lyrics for \(trackId)")
            throw LyricsError.unknownError
        }

        guard let ttml = String(data: data, encoding: .utf8), let timedLines = TTMLWordParser.parse(ttml) else {
            throw LyricsError.decodingError
        }

        let lines = timedLines.filter { !$0.isBackground }.map { LyricsLineDto(content: $0.text.lyricsNoteIfEmpty, offsetMs: $0.startMs) }
        guard lines.contains(where: { !$0.content.isEmpty }) else { throw LyricsError.noSuchSong }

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
    static func metadataValue(_ key: String, in ttml: String) -> String? {
        let pattern = "<amll:meta key=\"\(key)\" value=\"([A-Za-z0-9_.-]+)\""
        guard let range = ttml.range(of: pattern, options: .regularExpression) else { return nil }
        let match = String(ttml[range])
        guard let valueStart = match.range(of: "value=\"")?.upperBound else { return nil }
        let value = match[valueStart...].dropLast()
        return value.isEmpty ? nil : String(value)
    }
}
