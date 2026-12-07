import Foundation

// F2 (cascade design §4.4/§4.7): the merge engine. Pure functions over
// the component model — no fetching, no settings, no delivery. F3's
// cascade job collects per-source results in parallel and calls this
// when the official response is at hand; adoption follows the
// configured source order, and each component is adopted from the
// first candidate that satisfies its checks, or not at all
// (component-wise all-or-nothing, U6).
//
// The checks, per component (§4.4):
// - text: never overwritten from below. Only when the base has no text
//   does the first candidate with text become the new base, wholesale.
// - lineSync: the candidate's line count must equal the base's AND
//   every line pair's normalized text must match. The two are checked
//   and reported separately (F0 finding: counts matched in only 7 of
//   30 measured source pairs, and count-equal pairs still had text
//   mismatches — conflating the checks would hide which failed).
//   Absolute offset agreement is NOT required: measured same-
//   performance sources differ by tens to hundreds of ms per line,
//   so adoption takes the candidate's offsets as they are once the
//   line correspondence is certain.
// - wordSync: the strictest. (a) line counts equal, (b) every line's
//   syllable plainText normalized-matches the base line, (c) the
//   per-line re-anchor shifts must be consistent — see
//   `maxWordSyncAnchorSpreadMs`. Adopted syllables are re-anchored to
//   the base's line start times (per-line parallel shift, preserving
//   intra-line relative timing), so line sync stays the base's while
//   the word breakdown comes from below. A line whose re-anchored
//   syllables break monotonicity is downgraded to pseudo syllables
//   (all words lit at the line start) and recorded in the provenance
//   note; if every line downgrades, the component is rejected
//   instead — pseudo syllables are channel B's rendering fallback,
//   never a wordSync component (§4.2).

/// One candidate/component judgement from a merge, for the debug log
/// and provenance trail F3 surfaces (§4.7: failures are recorded per
/// source and component, and never affect other sources).
struct CascadeMergeDecision {
    enum Outcome: Equatable {
        case adopted
        case becameBase
        case notNeeded
        case noComponent
        case rejected(reason: String)
    }

    var source: LyricsSourceID
    var component: LyricsComponentKind
    var outcome: Outcome
}

struct CascadeMergeReport {
    var lyrics: CascadeLyrics
    var decisions: [CascadeMergeDecision]
}

enum CascadeMerger {
    /// Gate (c) for wordSync adoption: the spread (max − min) of the
    /// per-line re-anchor shifts must stay within this bound. A
    /// uniform shift of any size is harmless — re-anchoring removes
    /// it line by line — but shifts that disagree wildly across lines
    /// mean a different performance or edit, whose intra-song timing
    /// re-anchoring cannot repair. This is a gross-contradiction
    /// guard, not an absolute-offset tolerance: in the F0 fixture
    /// population (f2/generate_fixtures.py), every source pair whose
    /// line counts and full texts matched positionally had a shift
    /// spread of at most 10ms, while progressive tempo drift (the
    /// synthetic host-test case: +100ms more shift per line) produces
    /// spreads of seconds. The 2s bound sits far above the measured
    /// genuine population and below gross drift; the territory
    /// between is untested by the fixtures and adoption there is a
    /// deliberate judgement call under §4.4's "no gross contradiction"
    /// wording.
    static let maxWordSyncAnchorSpreadMs = 2_000

    static func merge(base: CascadeLyrics, candidates: [CascadeCandidate]) -> CascadeLyrics {
        mergeWithReport(base: base, candidates: candidates).lyrics
    }

    static func mergeWithReport(base: CascadeLyrics, candidates: [CascadeCandidate]) -> CascadeMergeReport {
        var result = base
        var decisions: [CascadeMergeDecision] = []

        // Rule 1 (text): the base's text is never overwritten. Only a
        // textless base adopts a candidate wholesale as the new base.
        if !result.hasText {
            var adoptedBase = false
            for candidate in candidates {
                if let adopted = CascadeLyrics.from(candidate: candidate, trackId: result.trackId) {
                    result = adopted
                    adoptedBase = true
                    decisions.append(.init(source: candidate.source, component: .text, outcome: .becameBase))
                    if adopted.hasLineSync {
                        decisions.append(.init(source: candidate.source, component: .lineSync, outcome: .becameBase))
                    }
                    if adopted.hasWordSync {
                        decisions.append(.init(source: candidate.source, component: .wordSync, outcome: .becameBase))
                    }
                } else {
                    decisions.append(.init(source: candidate.source, component: .text, outcome: .noComponent))
                }
                if adoptedBase { break }
            }
            guard adoptedBase else {
                return CascadeMergeReport(lyrics: result, decisions: decisions)
            }
        }

        // Rule 2 (lineSync): fill from the first candidate whose line
        // correspondence with the base text is certain.
        if !result.hasLineSync {
            for candidate in candidates {
                guard let dto = candidate.dto else {
                    decisions.append(.init(source: candidate.source, component: .lineSync, outcome: .noComponent))
                    continue
                }
                let candidateLines = CascadeLyrics.effectiveLines(from: dto)
                guard dto.timeSynced, CascadeLyrics.lineSyncIsValid(candidateLines) else {
                    decisions.append(.init(source: candidate.source, component: .lineSync, outcome: .noComponent))
                    continue
                }
                // The two F0 checks, kept separate on purpose.
                guard candidateLines.count == result.lines.count else {
                    decisions.append(.init(
                        source: candidate.source, component: .lineSync,
                        outcome: .rejected(reason: "line count mismatch: candidate \(candidateLines.count) vs base \(result.lines.count)")
                    ))
                    continue
                }
                if let mismatch = firstTextMismatch(base: result.lines, candidate: candidateLines) {
                    decisions.append(.init(
                        source: candidate.source, component: .lineSync,
                        outcome: .rejected(reason: "line text mismatch at line \(mismatch)")
                    ))
                    continue
                }
                for index in result.lines.indices {
                    result.lines[index].offsetMs = candidateLines[index].offsetMs
                }
                result.lineSynced = true
                result.provenance[.lineSync] = ComponentProvenance(
                    source: candidate.source,
                    fetchedAt: candidate.fetchedAt,
                    note: "aligned: \(candidateLines.count)/\(result.lines.count) lines"
                )
                appendCredit(candidate.source, dto: dto, to: &result)
                decisions.append(.init(source: candidate.source, component: .lineSync, outcome: .adopted))
                break
            }
        }

        // Rule 3 (wordSync): fill from the first candidate whose
        // syllables demonstrably belong to the base's lines, re-
        // anchored onto the base's line starts. Requires the base's
        // line sync — there is nothing to anchor to without it.
        if !result.hasWordSync {
            if !result.hasLineSync {
                for candidate in candidates where candidate.karaoke != nil {
                    decisions.append(.init(
                        source: candidate.source, component: .wordSync,
                        outcome: .rejected(reason: "base has no line sync to re-anchor to")
                    ))
                }
            } else {
                for candidate in candidates {
                    guard let karaoke = candidate.karaoke,
                          CascadeLyrics.wordSyncIsValid(karaoke) else {
                        decisions.append(.init(source: candidate.source, component: .wordSync, outcome: .noComponent))
                        continue
                    }
                    let candidateLines = CascadeLyrics.effectiveKaraoke(karaoke).lines
                    guard candidateLines.count == result.lines.count else {
                        decisions.append(.init(
                            source: candidate.source, component: .wordSync,
                            outcome: .rejected(reason: "line count mismatch: candidate \(candidateLines.count) vs base \(result.lines.count)")
                        ))
                        continue
                    }
                    if let mismatch = firstPlainTextMismatch(base: result.lines, candidate: candidateLines) {
                        decisions.append(.init(
                            source: candidate.source, component: .wordSync,
                            outcome: .rejected(reason: "line text mismatch at line \(mismatch)")
                        ))
                        continue
                    }
                    let shifts = zip(result.lines, candidateLines).map { baseLine, candidateLine in
                        (baseLine.offsetMs ?? 0) - candidateLine.startMs
                    }
                    let spread = (shifts.max() ?? 0) - (shifts.min() ?? 0)
                    guard spread <= maxWordSyncAnchorSpreadMs else {
                        decisions.append(.init(
                            source: candidate.source, component: .wordSync,
                            outcome: .rejected(reason: "re-anchor shift spread \(spread)ms exceeds \(maxWordSyncAnchorSpreadMs)ms (different performance or edit)")
                        ))
                        continue
                    }
                    let reanchored = reanchor(candidateLines, onto: result.lines)
                    guard reanchored.downgraded.count < candidateLines.count else {
                        decisions.append(.init(
                            source: candidate.source, component: .wordSync,
                            outcome: .rejected(reason: "re-anchoring broke monotonicity on every line")
                        ))
                        continue
                    }
                    var adopted = CascadeLyrics.effectiveKaraoke(karaoke)
                    adopted.lines = reanchored.lines
                    result.wordSync = adopted
                    let maxShift = shifts.map { abs($0) }.max() ?? 0
                    var note = "re-anchored: \(candidateLines.count) lines, max |shift| \(maxShift)ms"
                    if !reanchored.downgraded.isEmpty {
                        note += "; downgraded lines: \(reanchored.downgraded.map(String.init).joined(separator: ","))"
                    }
                    result.provenance[.wordSync] = ComponentProvenance(
                        source: candidate.source,
                        fetchedAt: candidate.fetchedAt,
                        note: note
                    )
                    appendCredit(candidate.source, dto: candidate.dto, to: &result)
                    decisions.append(.init(source: candidate.source, component: .wordSync, outcome: .adopted))
                    break
                }
            }
        }

        return CascadeMergeReport(lyrics: result, decisions: decisions)
    }

    // MARK: - Alignment checks

    /// Index of the first line pair whose normalized texts differ, or
    /// nil when every pair matches. Callers check counts first, so a
    /// nil here plus equal counts is full correspondence.
    private static func firstTextMismatch(base: [CascadeLine], candidate: [CascadeLine]) -> Int? {
        for (index, pair) in zip(base, candidate).enumerated() {
            if CascadeLyricsText.normalized(pair.0.content) != CascadeLyricsText.normalized(pair.1.content) {
                return index
            }
        }
        return nil
    }

    private static func firstPlainTextMismatch(base: [CascadeLine], candidate: [KaraokeLineDto]) -> Int? {
        for (index, pair) in zip(base, candidate).enumerated() {
            if CascadeLyricsText.normalized(pair.0.content) != CascadeLyricsText.normalized(pair.1.plainText) {
                return index
            }
        }
        return nil
    }

    // MARK: - Re-anchoring

    /// Shifts each candidate line so its start lands on the base
    /// line's start, preserving intra-line relative timing. Lines
    /// whose shifted syllables would start before their own line, run
    /// past the next line's start, or lose internal order are
    /// downgraded to pseudo syllables over the base line's text.
    private static func reanchor(
        _ candidateLines: [KaraokeLineDto],
        onto baseLines: [CascadeLine]
    ) -> (lines: [KaraokeLineDto], downgraded: [Int]) {
        var lines: [KaraokeLineDto] = []
        var downgraded: [Int] = []

        for (index, pair) in zip(baseLines, candidateLines).enumerated() {
            let (baseLine, candidateLine) = pair
            let baseStart = baseLine.offsetMs ?? 0
            let shift = baseStart - candidateLine.startMs
            let nextStart = index + 1 < baseLines.count ? (baseLines[index + 1].offsetMs ?? Int.max) : Int.max

            let shifted = candidateLine.syllables.map {
                KaraokeSyllableDto(
                    text: $0.text,
                    startMs: $0.startMs + shift,
                    endMs: $0.endMs + shift,
                    isPartOfWord: $0.isPartOfWord
                )
            }

            let ordered = zip(shifted, shifted.dropFirst()).allSatisfy { $0.startMs <= $1.startMs }
            let withinWindow = shifted.allSatisfy { $0.startMs >= baseStart && $0.startMs <= nextStart }

            if ordered && withinWindow {
                lines.append(KaraokeLineDto(
                    syllables: shifted,
                    startMs: baseStart,
                    endMs: max(candidateLine.endMs + shift, baseStart)
                ))
            } else {
                downgraded.append(index)
                let words = baseLine.content.split(whereSeparator: { $0.isWhitespace })
                lines.append(KaraokeLineDto(
                    syllables: words.map {
                        KaraokeSyllableDto(text: String($0), startMs: baseStart, endMs: baseStart, isPartOfWord: false)
                    },
                    startMs: baseStart,
                    endMs: max(candidateLine.endMs + shift, baseStart)
                ))
            }
        }

        return (lines, downgraded)
    }

    // MARK: - Credits

    /// §4.13: a source whose component is displayed gets a visible
    /// credit. The text source's credit leads; completions append
    /// theirs when not already credited.
    private static func appendCredit(_ source: LyricsSourceID, dto: LyricsDto?, to result: inout CascadeLyrics) {
        let credit = dto?.providerCredit ?? source.description
        if !result.credits.contains(credit) {
            result.credits.append(credit)
        }
    }
}
