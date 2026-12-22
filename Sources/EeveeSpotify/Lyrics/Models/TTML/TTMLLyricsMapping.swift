import Foundation

/// Mapping from parsed TTML lines to the app's lyric models, shared by
/// the TTML-serving sources (Unison, AMLL TTML DB).
enum TTMLLyricsMapping {
    static func karaoke(
        from lines: [TTMLWordParser.Line],
        providerName: String,
        providerUrl: String?,
        uploaderName: String?,
        uploaderUrl: String?
    ) -> KaraokeLyricsDto? {
        let wordLines = lines.filter { !$0.tokens.isEmpty }
        guard wordLines.contains(where: { Set($0.tokens.map(\.startMs)).count > 1 }) else { return nil }

        let mainAgent = lines.compactMap(\.agent).first
        let karaokeLines: [KaraokeLineDto] = wordLines.map { line in
            KaraokeLineDto(
                syllables: line.tokens.map {
                    KaraokeSyllableDto(text: $0.text, startMs: $0.startMs, endMs: $0.endMs, isPartOfWord: $0.gluedToNext)
                },
                startMs: line.startMs,
                endMs: line.endMs,
                isOpposite: line.agent != nil && line.agent != mainAgent,
                isBackground: line.isBackground
            )
        }

        return KaraokeLyricsDto(
            lines: karaokeLines,
            songWriters: [],
            providerCode: nil,
            providerName: providerName,
            providerUrl: providerUrl,
            uploaderName: uploaderName,
            uploaderUrl: uploaderUrl
        )
    }

    static func deliver(_ karaoke: KaraokeLyricsDto, trackId: String) {
        if LyricsDownloadHTTP.isDownloading {
            LyricsDownloadHTTP.downloadedKaraoke = karaoke
        } else {
            KaraokeLyricsStore.shared.recordParsed(trackId: trackId, lyrics: karaoke)
        }
    }
}
