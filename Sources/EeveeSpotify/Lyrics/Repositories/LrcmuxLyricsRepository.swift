import Foundation

/// Lyrics source backed by lrcmux
class LrcmuxLyricsRepository: LyricsRepository {
    static let shared = LrcmuxLyricsRepository()

    private static let baseUrl = "https://api.lrcmux.dev"

    private let session: URLSession

    private init() {
        session = LyricsProviderSupport.makeSession(timeout: 15)
    }

    func getLyrics(_ query: LyricsSearchQuery, options: LyricsOptions) throws -> LyricsDto {
        guard !query.title.isEmpty, !query.primaryArtist.isEmpty else {
            throw LyricsError.noSuchSong
        }

        var items = [
            URLQueryItem(name: "artist", value: query.primaryArtist),
            URLQueryItem(name: "title", value: query.title.strippedTrackTitle),
            URLQueryItem(name: "level", value: "word"),
            URLQueryItem(name: "format", value: "json")
        ]
        if let isrc = query.isrc, !isrc.isEmpty {
            items.append(URLQueryItem(name: "isrc", value: isrc))
        }
        if let duration = query.durationSeconds, duration > 0 {
            items.append(URLQueryItem(name: "duration", value: String(duration)))
        }
        var components = URLComponents(string: Self.baseUrl + "/get")
        components?.queryItems = items
        guard let url = components?.url?.absoluteString else { throw LyricsError.decodingError }

        let (data, status) = try LyricsProviderSupport.perform(url, session: session, logTag: "lrcmux")
        if status == 404 { throw LyricsError.noSuchSong }
        guard status == 200 else {
            LyricsProviderSupport.logHttpFailure(logTag: "lrcmux", statusCode: status, context: "Lyrics for \(query.title)")
            throw status >= 500 ? LyricsError.unknownError : LyricsError.noSuchSong
        }

        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let meta = root["meta"] as? [String: Any],
              let rawLines = root["lines"] as? [[String: Any]] else {
            throw LyricsError.decodingError
        }
        if meta["instrumental"] as? Bool == true { throw LyricsError.noSuchSong }
        // The search leaves out "(Instrumental)" or "- Live": check that the answer is that version.
        if let title = (root["track"] as? [String: Any])?["title"] as? String,
           !LyricsMatchVerification.versionsAgree(title, query.title) {
            writeDebugLog("[lrcmux] Rejected \(title) for \(query.title)")
            throw LyricsError.noSuchSong
        }

        let level = (meta["level"] as? String) ?? "none"
        let source = meta["source"] as? [String: Any]
        let sourceName = source?["name"] as? String
        let sourceUrl = (source?["url"] as? String).flatMap { $0.hasPrefix("https://") ? $0 : nil }

        var timed: [TTMLWordParser.Line] = []
        for raw in rawLines {
            let text = (raw["text"] as? String ?? "").trimmingCharacters(in: .whitespaces)
            let start = Self.intValue(raw["start"])
            let end = Self.intValue(raw["end"])

            var tokens: [TTMLWordParser.Token] = []
            if level == "word", let words = raw["words"] as? [[String: Any]] {
                for word in words {
                    guard let wordText = word["text"] as? String,
                          let wordStart = Self.intValue(word["start"]),
                          let wordEnd = Self.intValue(word["end"]), wordStart >= 0 else { continue }
                    let trimmed = wordText.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty else { continue }
                    tokens.append(TTMLWordParser.Token(
                        text: trimmed, startMs: wordStart, endMs: max(wordEnd, wordStart),
                        gluedToNext: !(wordText.last?.isWhitespace ?? false)
                    ))
                }
                // Providers differ on whether word text carries its
                // trailing space; when none does, recover the word
                // boundaries from the line's own text.
                if tokens.count > 1, !(words.contains { ($0["text"] as? String)?.last?.isWhitespace == true }) {
                    let syllables = tokens.map {
                        KaraokeSyllableDto(text: $0.text, startMs: $0.startMs, endMs: $0.endMs, isPartOfWord: false)
                    }.markingWordBoundaries(lineText: text)
                    for index in tokens.indices { tokens[index].gluedToNext = syllables[index].isPartOfWord }
                }
                if !tokens.isEmpty { tokens[tokens.count - 1].gluedToNext = false }
            }

            guard level != "none" else {
                timed.append(TTMLWordParser.Line(directText: text, startMs: 0, endMs: 0))
                continue
            }
            guard let start else { continue }
            timed.append(TTMLWordParser.Line(
                tokens: tokens, directText: text, startMs: start,
                endMs: max(end ?? start, tokens.last?.endMs ?? start)
            ))
        }

        let timeSynced = level != "none"
        let lines = timed.map {
            LyricsLineDto(content: $0.text.lyricsNoteIfEmpty, offsetMs: timeSynced ? $0.startMs : nil)
        }
        guard lines.contains(where: { !$0.content.isEmpty }) else { throw LyricsError.noSuchSong }

        let credit = sourceName.map { "lrcmux (\($0))" } ?? "lrcmux"
        let dto = LyricsDto(
            lines: lines,
            timeSynced: timeSynced,
            romanization: lines.map(\.content).canBeRomanized ? .canBeRomanized : .original,
            providerCredit: credit
        )

        if level == "word",
           let karaoke = TTMLLyricsMapping.karaoke(
                from: timed, providerName: "lrcmux", providerUrl: nil,
                uploaderName: sourceName, uploaderUrl: sourceUrl
           ) {
            TTMLLyricsMapping.deliver(karaoke, trackId: query.spotifyTrackId)
        }
        return dto
    }

    private static func intValue(_ value: Any?) -> Int? {
        if let int = value as? Int { return int }
        if let double = value as? Double, double.isFinite { return Int(double) }
        return nil
    }
}
