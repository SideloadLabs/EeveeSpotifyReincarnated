import Foundation

// F2 (cascade design §4.2/§4.3): the official Spotify response as the
// cascade's base, judged through Eevee's minimal protobuf schema — the
// same observable range F1's completeness check uses.
//
// Word sync is deliberately NOT judged here. Whether the official
// payload carries syllables is not observable through Eevee's schema
// (§4.3: in a configuration where it cannot be observed, the official
// word sync is something to preserve and pass through — F1's job — not
// something Eevee actively judges or replaces). This adapter therefore
// never claims a wordSync component for the official base; when the
// merger fills wordSync from a lower source, that fill is for the
// Eevee karaoke view (channel B) on songs where the fill's alignment
// checks pass, per §4.4 rule 3 / §4.15.

extension CascadeLyrics {
    /// The official response as a base value. Blank lines are dropped
    /// (see CascadeLyrics+Adapters for the shared normalization
    /// decision); the delivered payload itself is unaffected — F1
    /// delivers the original bytes, this model only feeds merging.
    static func official(trackId: String, lyrics: Lyrics, fetchedAt: Date) -> CascadeLyrics {
        let data = lyrics.data
        var result = CascadeLyrics(trackId: trackId)
        result.lines = data.lines
            .filter { !CascadeLyricsText.isBlank($0.content) }
            .map { CascadeLine(content: $0.content, offsetMs: Int($0.offsetMs)) }

        // §4.3 text: non-blank lines exist and the restriction does not
        // block display. As in F1, a restriction other than
        // `.unrestricted` counts as unusable while the value-to-display
        // mapping is unconfirmed (§6).
        guard data.restriction == .unrestricted,
              !result.lines.isEmpty else {
            result.lines = []
            return result
        }

        result.provenance[.text] = ComponentProvenance(
            source: .spotifyOfficial, fetchedAt: fetchedAt, note: nil
        )
        if !data.providedBy.isEmpty {
            result.credits = [data.providedBy]
        }

        // §4.3 lineSync: timeSynchronized plus per-line offsets that
        // satisfy the shared validity shape. (Eevee's LyricsLine
        // .offsetMs is a plain proto3 scalar, so per-line presence is
        // not observable; validity over the values is the strongest
        // check the schema supports — the same caveat as F1.)
        if data.timeSynchronized && lineSyncIsValid(result.lines) {
            result.lineSynced = true
            result.provenance[.lineSync] = ComponentProvenance(
                source: .spotifyOfficial, fetchedAt: fetchedAt, note: nil
            )
        } else {
            // Without valid line sync the offsets carry no component;
            // clear them so a later fill starts from a clean text base.
            result.lines = result.lines.map { CascadeLine(content: $0.content, offsetMs: nil) }
        }

        return result
    }
}
