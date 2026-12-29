import Foundation

extension PetitLyricsData {
    /// Builds the channel-B karaoke DTO from a wordsSynced (type 3) record — PetitLyrics as a word-sync donor
    /// (overnight analysis B).
    func karaokeLyrics() -> KaraokeLyricsDto? {
        var karaokeLines: [KaraokeLineDto] = []
        for line in lines {
            var syllables: [KaraokeSyllableDto] = []
            for (index, word) in line.words.enumerated() {
                guard let text = word.wordstring, !text.isEmpty else { continue }
                let nextStart = line.words.dropFirst(index + 1).first?.starttime
                let end = word.endtime ?? nextStart ?? word.starttime
                syllables.append(KaraokeSyllableDto(
                    text: text,
                    startMs: word.starttime,
                    endMs: max(end, word.starttime),
                    isPartOfWord: false
                ))
            }
            guard !syllables.isEmpty else { continue }
            karaokeLines.append(KaraokeLineDto(
                syllables: syllables.markingWordBoundaries(lineText: line.linestring),
                startMs: syllables.first!.startMs,
                endMs: syllables.last!.endMs
            ))
        }
        guard !karaokeLines.isEmpty else { return nil }
        return KaraokeLyricsDto(
            lines: karaokeLines,
            songWriters: [],
            providerCode: nil,
            providerName: "PetitLyrics"
        )
    }
}
