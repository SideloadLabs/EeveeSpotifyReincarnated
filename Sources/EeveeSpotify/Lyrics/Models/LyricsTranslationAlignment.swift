import Foundation

/// Pairs a timestamped translation with the body's lines when the two clocks disagree slightly — the
/// alignment half of source-supplied translation adoption (the other half.
enum LyricsTranslationAlignment {
    /// Maximum |body offset − translation timestamp| for one pair.
    static let toleranceMs = 25

    /// The translation's lines reordered into body order, or nil when the two cannot be aligned with
    /// certainty: a count mismatch, a body line without an offset, a duplicated translation timestamp.
    static func alignedLines(
        translationTimed: [(startMs: Int, text: String)],
        bodyOffsetsMs: [Int?]
    ) -> [String]? {
        guard !translationTimed.isEmpty,
              translationTimed.count == bodyOffsetsMs.count else {
            return nil
        }

        let sortedTranslation = translationTimed.sorted { $0.startMs < $1.startMs }

        for index in sortedTranslation.indices.dropFirst() {
            // A repeated timestamp would make the pairing ambiguous.
            guard sortedTranslation[index].startMs != sortedTranslation[index - 1].startMs else {
                return nil
            }
        }

        var bodyEntries: [(index: Int, offsetMs: Int)] = []

        for (index, offsetMs) in bodyOffsetsMs.enumerated() {
            guard let offsetMs else {
                return nil
            }

            bodyEntries.append((index: index, offsetMs: offsetMs))
        }

        let sortedBody = bodyEntries.sorted { $0.offsetMs < $1.offsetMs }

        var lines = [String](repeating: "", count: bodyOffsetsMs.count)

        for (body, translation) in zip(sortedBody, sortedTranslation) {
            guard abs(body.offsetMs - translation.startMs) <= toleranceMs else {
                return nil
            }

            lines[body.index] = translation.text
        }

        return lines
    }
}
