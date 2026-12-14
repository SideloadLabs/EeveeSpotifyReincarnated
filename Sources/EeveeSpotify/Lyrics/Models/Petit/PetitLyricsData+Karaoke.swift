import Foundation

extension PetitLyricsData {
    /// Builds the channel-B karaoke DTO from a wordsSynced (type 3)
    /// record — PetitLyrics as a word-sync donor (overnight
    /// analysis B). Each Petit word carries start/end times in ms,
    /// a character count, and its text, which map directly onto
    /// Eevee's syllable model (one Petit word = one syllable). The
    /// units can be single characters, so word boundaries are
    /// restored against the line string — otherwise every letter
    /// renders as its own word. Pure and host-testable: the
    /// repository publishes the result through the same
    /// KaraokeLyricsStore / download handoff Spicy and LiriQo use,
    /// and no extra request is made — the data is already in the
    /// response the line-synced path fetched.
    ///
    /// Returns nil when the record carries no usable word text
    /// (older responses without `wordstring` stay line-only, exactly
    /// as before this donor path existed). A word without an
    /// `endtime` ends where the next word starts; the last word of
    /// a line ends at its own start (clamped by the line's span).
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
