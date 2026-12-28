import Foundation

/// Lyrics source backed by KuGou's public lyric endpoints
class KugouLyricsRepository: LyricsRepository {
    static let shared = KugouLyricsRepository()

    /// Candidates further than this from the playing track's length are
    /// other recordings (live, remix), not the song.
    private static let maxDurationDriftSeconds = 6

    private let session: URLSession

    private init() {
        session = LyricsProviderSupport.makeSession(timeout: 12)
    }

    func getLyrics(_ query: LyricsSearchQuery, options: LyricsOptions) throws -> LyricsDto {
        guard !query.title.isEmpty, !query.primaryArtist.isEmpty else {
            throw LyricsError.noSuchSong
        }

        let keyword = "\(NeteaseLyricsRepository.firstArtist(query.primaryArtist)) - \(query.title.strippedTrackTitle)"
        var items = [
            URLQueryItem(name: "ver", value: "1"),
            URLQueryItem(name: "man", value: "yes"),
            URLQueryItem(name: "client", value: "mobi"),
            URLQueryItem(name: "keyword", value: keyword),
            URLQueryItem(name: "hash", value: ""),
            URLQueryItem(name: "album_audio_id", value: "")
        ]
        if let duration = query.durationSeconds, duration > 0 {
            items.append(URLQueryItem(name: "duration", value: String(duration * 1000)))
        }

        let searchData = try get(hosts: ["https://krcs.kugou.com/search", "http://krcs.kugou.com/search"], items: items)
        guard let search = try? JSONSerialization.jsonObject(with: searchData) as? [String: Any],
              let candidates = search["candidates"] as? [[String: Any]], !candidates.isEmpty else {
            throw LyricsError.noSuchSong
        }

        // The search leaves out "(Instrumental)" or "- Live": keep only that version.
        let sameVersion = candidates.filter {
            LyricsMatchVerification.versionsAgree($0["song"] as? String ?? "", query.title)
        }
        guard let best = Self.bestCandidate(sameVersion, wantedSeconds: query.durationSeconds) else {
            throw LyricsError.noSuchSong
        }

        let downloadData = try get(
            hosts: ["https://lyrics.kugou.com/download"],
            items: [
                URLQueryItem(name: "ver", value: "1"),
                URLQueryItem(name: "client", value: "pc"),
                URLQueryItem(name: "id", value: best.id),
                URLQueryItem(name: "accesskey", value: best.accessKey),
                URLQueryItem(name: "fmt", value: "lrc"),
                URLQueryItem(name: "charset", value: "utf8")
            ]
        )
        guard let download = try? JSONSerialization.jsonObject(with: downloadData) as? [String: Any],
              let encoded = download["content"] as? String,
              let decoded = Data(base64Encoded: encoded),
              let lrc = String(data: decoded, encoding: .utf8) else {
            throw LyricsError.noSuchSong
        }

        let parsed = NeteaseLyricsRepository.droppingCredits(UnisonLyricsRepository.parseLrc(lrc))
        let lines = parsed.map { LyricsLineDto(content: $0.text.lyricsNoteIfEmpty, offsetMs: $0.startMs) }
        guard lines.contains(where: { !$0.content.isEmpty }) else { throw LyricsError.noSuchSong }

        return LyricsDto(
            lines: lines,
            timeSynced: true,
            romanization: lines.map(\.content).canBeRomanized ? .canBeRomanized : .original,
            providerCredit: "KuGou"
        )
    }

    /// Closest-length candidate, ties broken by KuGou's own score. With
    /// no known track length the highest score wins.
    static func bestCandidate(
        _ candidates: [[String: Any]],
        wantedSeconds: Int?
    ) -> (id: String, accessKey: String)? {
        struct Entry { var id: String; var accessKey: String; var drift: Int; var score: Int }

        let entries: [Entry] = candidates.compactMap { candidate in
            guard let rawId = candidate["id"], let accessKey = candidate["accesskey"] as? String,
                  !accessKey.isEmpty else { return nil }
            let id = String(describing: rawId)
            guard !id.isEmpty, id.allSatisfy({ $0.isNumber || $0.isLetter }) else { return nil }
            let milliseconds = (candidate["duration"] as? Int) ?? 0
            let drift = wantedSeconds.map { abs(milliseconds / 1000 - $0) } ?? 0
            return Entry(id: id, accessKey: accessKey, drift: drift, score: (candidate["score"] as? Int) ?? 0)
        }

        let acceptable = entries.filter { wantedSeconds == nil || $0.drift <= maxDurationDriftSeconds }
        guard let best = acceptable.min(by: { ($0.drift, -$0.score) < ($1.drift, -$1.score) }) else { return nil }
        return (best.id, best.accessKey)
    }

    private func get(hosts: [String], items: [URLQueryItem]) throws -> Data {
        var lastError: Error = LyricsError.noSuchSong
        for host in hosts {
            var components = URLComponents(string: host)
            components?.queryItems = items
            guard let url = components?.url?.absoluteString else { continue }
            do {
                let (data, status) = try LyricsProviderSupport.perform(url, session: session, logTag: "KuGou")
                if status == 200 { return data }
                lastError = status >= 500 ? LyricsError.unknownError : LyricsError.noSuchSong
            } catch {
                lastError = error
            }
        }
        throw lastError
    }
}
