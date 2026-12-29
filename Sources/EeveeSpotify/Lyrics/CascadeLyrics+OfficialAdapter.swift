import Foundation

// F2 (cascade design §4.2/§4.3): the official Spotify response as the cascade's base, judged through Eevee's
// minimal protobuf schema — the same observable range F1's completeness check uses.

extension CascadeLyrics {
    /// The official response as a base value. Blank lines are dropped (see CascadeLyrics+Adapters for the
    /// shared normalization decision); the delivered payload itself is unaffected.
    static func official(trackId: String, lyrics: Lyrics, fetchedAt: Date) -> CascadeLyrics {
        let data = lyrics.data
        var result = CascadeLyrics(trackId: trackId)
        result.lines = data.lines
            .filter { !CascadeLyricsText.isBlank($0.content) }
            .map { CascadeLine(content: $0.content, offsetMs: Int($0.offsetMs)) }

        // §4.3 text: non-blank lines exist and the restriction does not block display.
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

        // §4.3 lineSync: timeSynchronized plus per-line offsets that satisfy the shared validity shape.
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
