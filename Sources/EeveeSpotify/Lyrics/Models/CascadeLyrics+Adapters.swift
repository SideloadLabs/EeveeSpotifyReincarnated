import Foundation

// F2 (cascade design §4.2): conversions between the existing per-source
// result shapes and the cascade's component model. This is a new
// conversion layer only — no repository's fetch code changes, and the
// official-protobuf conversion lives in CascadeLyrics+OfficialAdapter
// next to the F1 pass-through.
//
// One normalization decision applies to every adapter: lines whose
// content is blank are dropped. Design §4.3 itself defines the text and
// lineSync components over non-blank lines ("lines that are not
// blank-only", "every line except blank lines"), and every source's
// parser already drops blanks, so the component model compares like
// with like. This affects only the merge model; F1's pass-through
// delivery of the official payload is byte-level and untouched.

extension CascadeLyrics {
    /// The line set a `LyricsDto` contributes to the component model:
    /// blank lines removed, order preserved.
    static func effectiveLines(from dto: LyricsDto) -> [CascadeLine] {
        dto.lines
            .filter { !CascadeLyricsText.isBlank($0.content) }
            .map { CascadeLine(content: $0.content, offsetMs: $0.offsetMs) }
    }

    /// Whether a line set carries a valid lineSync component (§4.3's
    /// validity shape): every line has an offset, offsets are
    /// non-negative and monotonically non-decreasing, and multi-line
    /// lyrics have at least one positive offset.
    static func lineSyncIsValid(_ lines: [CascadeLine]) -> Bool {
        let offsets = lines.map { $0.offsetMs }
        guard offsets.allSatisfy({ $0 != nil && $0! >= 0 }) else { return false }
        let values = offsets.map { $0! }
        guard zip(values, values.dropFirst()).allSatisfy({ $0 <= $1 }) else { return false }
        return values.count <= 1 || values.contains { $0 > 0 }
    }

    /// Whether a karaoke payload is a real wordSync component: at
    /// least one line, every line carrying syllables whose timings are
    /// internally ordered. (Whether it aligns with a given base is the
    /// merger's separate check, §4.4.)
    static func wordSyncIsValid(_ karaoke: KaraokeLyricsDto) -> Bool {
        let lines = karaoke.lines.filter { !CascadeLyricsText.isBlank($0.plainText) }
        guard !lines.isEmpty else { return false }
        return lines.allSatisfy { line in
            !line.syllables.isEmpty
                && zip(line.syllables, line.syllables.dropFirst())
                    .allSatisfy { $0.startMs <= $1.startMs }
                && line.syllables.allSatisfy { $0.endMs >= $0.startMs }
        }
    }

    /// The karaoke payload with blank lines removed, so its line set
    /// corresponds to the component model's text lines.
    static func effectiveKaraoke(_ karaoke: KaraokeLyricsDto) -> KaraokeLyricsDto {
        var filtered = karaoke
        filtered.lines = karaoke.lines.filter { !CascadeLyricsText.isBlank($0.plainText) }
        return filtered
    }

    /// A candidate's result as a standalone `CascadeLyrics` — used by
    /// the merger when the base has no text and this candidate becomes
    /// the new base (design §4.4 rule 1: adopted wholesale, with its
    /// lineSync and wordSync becoming candidates at the same time).
    /// Returns nil when the candidate has no text component.
    static func from(candidate: CascadeCandidate, trackId: String) -> CascadeLyrics? {
        guard let dto = candidate.dto else { return nil }
        let lines = effectiveLines(from: dto)
        guard lines.contains(where: { !CascadeLyricsText.isBlank($0.content) }) else { return nil }

        var result = CascadeLyrics(trackId: trackId)
        result.lines = lines
        result.translation = dto.translation
        result.romanization = dto.romanization
        result.provenance[.text] = ComponentProvenance(
            source: candidate.source, fetchedAt: candidate.fetchedAt, note: nil
        )
        result.credits = [dto.providerCredit ?? candidate.source.description]

        if dto.timeSynced && lineSyncIsValid(lines) {
            result.lineSynced = true
            result.provenance[.lineSync] = ComponentProvenance(
                source: candidate.source, fetchedAt: candidate.fetchedAt, note: nil
            )
        }

        if let karaoke = candidate.karaoke, wordSyncIsValid(karaoke) {
            result.wordSync = effectiveKaraoke(karaoke)
            result.provenance[.wordSync] = ComponentProvenance(
                source: candidate.source, fetchedAt: candidate.fetchedAt, note: nil
            )
        }

        return result
    }

    /// Channel A (design §4.2): the merged lines back in the shape the
    /// existing delivery path consumes. `LyricsDto.toSpotifyLyricsData`
    /// performs the actual protobuf conversion from here, unchanged.
    /// The provider credit names every contributing source when a
    /// completion happened (§4.13: the official credit is respected,
    /// completions are appended, never disguised).
    func toLyricsDto() -> LyricsDto {
        LyricsDto(
            lines: lines.map { LyricsLineDto(content: $0.content, offsetMs: $0.offsetMs) },
            timeSynced: lineSynced,
            romanization: romanization,
            translation: translation,
            providerCredit: credits.isEmpty ? nil : credits.joined(separator: " / ")
        )
    }

    /// Channel B (design §4.2/§4.15): real word sync when the wordSync
    /// component was adopted; otherwise the existing line-synced pseudo
    /// fill over the merged lines. The pseudo fill is a rendering
    /// fallback only — it is never recorded as a wordSync component
    /// (`hasWordSync` stays false).
    func karaokeForChannelB() -> KaraokeLyricsDto? {
        if let wordSync { return wordSync }
        guard hasLineSync else { return nil }
        return KaraokeLyricsDto.lineSynced(
            from: toLyricsDto(),
            providerName: credits.first
        )
    }
}
