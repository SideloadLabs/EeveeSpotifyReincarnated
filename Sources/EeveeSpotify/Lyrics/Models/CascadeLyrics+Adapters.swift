import Foundation

// F2 (cascade design §4.2): conversions between the existing per-source result shapes and the cascade's
// component model.

extension CascadeLyrics {
    /// The line set a `LyricsDto` contributes to the component model:
    /// blank lines removed, order preserved.
    static func effectiveLines(from dto: LyricsDto) -> [CascadeLine] {
        dto.lines
            .filter { !CascadeLyricsText.isBlank($0.content) }
            .map { CascadeLine(content: $0.content, offsetMs: $0.offsetMs) }
    }

    /// Whether a line set carries a valid lineSync component (§4.3's validity shape): every line has an
    /// offset, offsets are non-negative and monotonically non-decreasing.
    static func lineSyncIsValid(_ lines: [CascadeLine]) -> Bool {
        let offsets = lines.map { $0.offsetMs }
        guard offsets.allSatisfy({ $0 != nil && $0! >= 0 }) else { return false }
        let values = offsets.map { $0! }
        guard zip(values, values.dropFirst()).allSatisfy({ $0 <= $1 }) else { return false }
        return values.count <= 1 || values.contains { $0 > 0 }
    }

    /// Whether a karaoke payload is the pseudo word sync derived from line timing alone: every syllable of
    /// every text line sits exactly on its line's start with zero duration.
    static func isPseudoWordSync(_ karaoke: KaraokeLyricsDto) -> Bool {
        let lines = karaoke.lines.filter { !CascadeLyricsText.isBlank($0.plainText) }
        guard !lines.isEmpty else { return false }
        return lines.allSatisfy { line in
            !line.syllables.isEmpty
                && line.syllables.allSatisfy {
                    $0.startMs == line.startMs && $0.endMs == line.startMs
                }
        }
    }

    /// Whether a karaoke payload is a real wordSync component: at least one line, every line carrying
    /// syllables whose timings are internally ordered, and not the line-timing pseudo shape above.
    static func wordSyncIsValid(_ karaoke: KaraokeLyricsDto) -> Bool {
        guard !isPseudoWordSync(karaoke) else { return false }
        let lines = karaoke.lines.filter { !CascadeLyricsText.isBlank($0.plainText) }
        guard !lines.isEmpty else { return false }
        return lines.allSatisfy { line in
            !line.syllables.isEmpty
                && zip(line.syllables, line.syllables.dropFirst())
                    .allSatisfy { $0.startMs <= $1.startMs }
                && line.syllables.allSatisfy { $0.endMs >= $0.startMs }
        }
    }

    /// Whether channel B should replace what it is currently showing with a later store value (audit B-4): an
    /// upgrade only.
    static func channelBShouldUpgrade(current: KaraokeLyricsDto?, stored: KaraokeLyricsDto) -> Bool {
        guard let current else { return true }
        return isPseudoWordSync(current) && !isPseudoWordSync(stored)
    }

    /// The karaoke payload with blank lines removed, so its line set
    /// corresponds to the component model's text lines.
    static func effectiveKaraoke(_ karaoke: KaraokeLyricsDto) -> KaraokeLyricsDto {
        var filtered = karaoke
        filtered.lines = karaoke.lines.filter { !CascadeLyricsText.isBlank($0.plainText) }
        return filtered
    }

    /// A candidate's result as a standalone `CascadeLyrics` — used by the merger when the base has no text
    /// and this candidate becomes the new base (design §4.4 rule 1: adopted wholesale.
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

    /// Channel A (design §4.2): the merged lines back in the shape the existing delivery path consumes.
    /// `LyricsDto.toSpotifyLyricsData` performs the actual protobuf conversion from here, unchanged.
    func toLyricsDto() -> LyricsDto {
        LyricsDto(
            lines: lines.map { LyricsLineDto(content: $0.content, offsetMs: $0.offsetMs) },
            timeSynced: lineSynced,
            romanization: romanization,
            translation: translation,
            providerCredit: credits.isEmpty ? nil : credits.joined(separator: " / ")
        )
    }

    /// Channel B (design §4.2/§4.15): real word sync when the wordSync component was adopted; otherwise the
    /// existing line-synced pseudo fill over the merged lines.
    func karaokeForChannelB() -> KaraokeLyricsDto? {
        if let wordSync { return wordSync }
        guard hasLineSync else { return nil }
        return KaraokeLyricsDto.lineSynced(
            from: toLyricsDto(),
            providerName: credits.first
        )
    }
}
