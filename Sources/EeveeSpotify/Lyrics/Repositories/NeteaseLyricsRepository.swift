import Foundation

/// Lyrics source backed by NetEase Cloud Music's public web endpoints
class NeteaseLyricsRepository: LyricsRepository {
    static let shared = NeteaseLyricsRepository()

    private static let baseUrl = "https://music.163.com"
    private static let providerName = "NetEase"
    private static let headers = [
        "Referer": "https://music.163.com/",
        "Cookie": "NMTID=00OAVK3xqDG726ITU6jopU6jF2yMk0AAAGCO8l1BA; _iuqxldmzr_=32; os=pc"
    ]

    private let session: URLSession

    private init() {
        session = LyricsProviderSupport.makeSession(timeout: 12)
    }

    func getLyrics(_ query: LyricsSearchQuery, options: LyricsOptions) throws -> LyricsDto {
        guard !query.title.isEmpty, !query.primaryArtist.isEmpty else {
            throw LyricsError.noSuchSong
        }

        let songId = try findSongId(query)

        let (data, status) = try LyricsProviderSupport.perform(
            "\(Self.baseUrl)/api/song/lyric?id=\(songId)&lv=1&yv=1",
            session: session,
            logTag: "NetEase",
            headers: Self.headers
        )
        guard status == 200,
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw status >= 500 || status == 0 ? LyricsError.unknownError : LyricsError.noSuchSong
        }

        let yrc = (root["yrc"] as? [String: Any])?["lyric"] as? String ?? ""
        let lrc = (root["lrc"] as? [String: Any])?["lyric"] as? String ?? ""

        var timedLines: [TTMLWordParser.Line] = []
        if !yrc.isEmpty {
            timedLines = NeteaseYrcParser.parse(yrc)
        }
        let wordSynced = !timedLines.isEmpty
        if timedLines.isEmpty {
            timedLines = UnisonLyricsRepository.parseLrc(lrc)
        }
        timedLines = Self.droppingCredits(timedLines)

        guard !timedLines.isEmpty,
              !timedLines.contains(where: { $0.text.contains("纯音乐") }) else {
            throw LyricsError.noSuchSong
        }

        let lines = timedLines.map { LyricsLineDto(content: $0.text.lyricsNoteIfEmpty, offsetMs: $0.startMs) }
        let dto = LyricsDto(
            lines: lines,
            timeSynced: true,
            romanization: lines.map(\.content).canBeRomanized ? .canBeRomanized : .original,
            providerCredit: Self.providerName
        )

        if wordSynced,
           let karaoke = TTMLLyricsMapping.karaoke(
                from: timedLines,
                providerName: Self.providerName,
                providerUrl: "\(Self.baseUrl)/song?id=\(songId)",
                uploaderName: nil,
                uploaderUrl: nil
           ) {
            TTMLLyricsMapping.deliver(karaoke, trackId: query.spotifyTrackId)
        }

        return dto
    }

    // MARK: - Search

    static func firstArtist(_ artist: String) -> String {
        artist.components(separatedBy: ", ").first ?? artist
    }

    private func findSongId(_ query: LyricsSearchQuery) throws -> Int {
        var components = URLComponents(string: Self.baseUrl + "/api/search/pc")
        components?.queryItems = [
            URLQueryItem(name: "s", value: "\(query.title.strippedTrackTitle) \(Self.firstArtist(query.primaryArtist))"),
            URLQueryItem(name: "type", value: "1"),
            URLQueryItem(name: "limit", value: "6"),
            URLQueryItem(name: "offset", value: "0")
        ]
        guard let url = components?.url?.absoluteString else { throw LyricsError.decodingError }

        let (data, status) = try LyricsProviderSupport.perform(url, session: session, logTag: "NetEase", headers: Self.headers)
        guard status == 200,
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let songs = (root["result"] as? [String: Any])?["songs"] as? [[String: Any]] else {
            throw LyricsError.noSuchSong
        }

        let wantedArtist = LyricsProviderSupport.normalizedForMatch(Self.firstArtist(query.primaryArtist))
        for song in songs {
            guard let id = song["id"] as? Int, let name = song["name"] as? String,
                  UnisonLyricsRepository.titlesAgree(name, query.title) else { continue }

            let artists = (song["artists"] as? [[String: Any]] ?? song["ar"] as? [[String: Any]] ?? [])
                .compactMap { $0["name"] as? String }
                .map(LyricsProviderSupport.normalizedForMatch)
            let artistAgrees = artists.contains { $0.contains(wantedArtist) || wantedArtist.contains($0) }

            var durationAgrees = true
            if let wanted = query.durationSeconds,
               let milliseconds = (song["duration"] as? Int) ?? (song["dt"] as? Int) {
                durationAgrees = abs(milliseconds / 1000 - wanted) <= 3
            }

            if artistAgrees && durationAgrees { return id }
        }
        throw LyricsError.noSuchSong
    }

    // MARK: - Helpers

    /// NetEase opens most lyrics with timed credit lines ("作词 : …",
    /// "作曲 : …"); they are not lyrics.
    static func droppingCredits(_ lines: [TTMLWordParser.Line]) -> [TTMLWordParser.Line] {
        let creditPrefixes = ["作词", "作曲", "编曲", "制作人", "混音", "母带", "录音", "Lyrics by", "Composed by", "Arranged by"]
        var result = lines
        while let first = result.first, first.startMs < 30_000,
              creditPrefixes.contains(where: { prefix in
                  let text = first.text
                  guard text.hasPrefix(prefix) else { return false }
                  let tail = text.dropFirst(prefix.count).trimmingCharacters(in: .whitespaces)
                  return tail.hasPrefix(":") || tail.hasPrefix("：")
              }) {
            result.removeFirst()
        }
        return result
    }
}
