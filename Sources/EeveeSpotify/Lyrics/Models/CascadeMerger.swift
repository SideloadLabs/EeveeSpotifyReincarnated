import Foundation

// F2 (cascade design §4.4/§4.7): the merge engine. Pure functions over
// the component model — no fetching, no settings, no delivery. F3's
// cascade job collects per-source results in parallel and calls this
// when the official response is at hand; adoption follows the
// configured source order, and each component is adopted from the
// first candidate that satisfies its checks, or not at all
// (component-wise all-or-nothing, U6).
//
// The checks, per component (§4.4 as revised 2026-12-08 — see the
// design document's §4.4 revision note):
// - text: never overwritten from below. Only when the base has no text
//   does the first candidate with text become the new base, wholesale.
// - lineSync / wordSync: the candidate must demonstrably be the SAME
//   performance and edition as the base, judged on the normalized
//   word stream rather than on line correspondence (the F0 official
//   measurement: official line segmentation is phrase-level, so the
//   old line-count + per-line text identity matched 0 of 29 real
//   official×custom pairs). The identity gate ("C1") is:
//     * word-stream recall ≥ 0.95 (bag of words over the
//       concatenated normalized non-blank lines),
//     * base-line coverage ≥ 0.90 (fraction of base lines whose words
//       are at least half anchored in the word-stream alignment),
//     * for wordSync only, word-stream precision ≥ 0.95 AND the
//       re-anchor residual p95 ≤ 1000ms (per-line start drift
//       between text-matched lines, median removed — a uniform
//       offset is harmless, disagreement is a different
//       performance/edit).
//   Precision is NOT required for lineSync (user decision
//   2026-12-08, design §4.4 second revision): precision measures
//   the donor's EXTRA words, and a base whose text is an abridged
//   transcription of the same performance (refrains not written
//   down — the measured Our Memories case: recall 0.987, coverage
//   1.000, precision 0.838) fails it despite being the same
//   performance. Adopted lineSync only derives per-base-line
//   offsets, so donor-only words never enter the result; recall
//   and coverage carry the edition defence there. WordSync
//   adoption redistributes donor timing onto the base's words,
//   so its gate keeps precision (and the residual guard).
//   Adopted line offsets are derived per base line (text-matched
//   donor lines anchor directly, the rest interpolate by word
//   position); adopted word timing is REDISTRIBUTED over the base's
//   own words via the word-stream alignment — the base's text and
//   line starts never change, and the donor's segmentation is
//   irrelevant. Words no donor word anchors to are interpolated
//   between their timed neighbours (the pseudo line-start treatment
//   remains only at the stream's edges), and their lines are
//   recorded in the provenance note.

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
    /// C1 gate thresholds (§4.4 revised): word-stream identity.
    /// Recall for both sync components; precision for wordSync only
    /// (lineSync drops the precision requirement — §4.4, 2026-12-08).
    static let minWordStreamIdentity = 0.95
    /// C1 gate: base-line coverage under the word-stream alignment.
    static let minBaseLineCoverage = 0.90
    /// C1 gate (wordSync): the p95 of per-line re-anchor residuals
    /// (median drift removed) must stay within this bound. The
    /// measured genuine population tops out at 792ms while the
    /// known-bad pairs sit at 44.9s and beyond — 1000ms is the
    /// valley between them (overnight simulation A, §4).
    static let maxResidualP95Ms = 1_000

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

        // Rule 2 (lineSync): fill from the first candidate whose word
        // stream identifies it as the same performance/edition as the
        // base (C1 identity, without the timing guard — the base has
        // no line times to guard against — and without the precision
        // requirement: the derived offsets land on the base's own
        // lines only, so extra donor words are harmless; §4.4
        // 2026-12-08). Offsets are derived per base line from the
        // donor's line starts.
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
                let assessment = assessIdentity(
                    base: result.lines,
                    donorLines: candidateLines.map { DonorLine(text: $0.content, startMs: $0.offsetMs, words: nil) }
                )
                if let reason = identityRejection(assessment, requireResidual: false, requirePrecision: false) {
                    decisions.append(.init(source: candidate.source, component: .lineSync,
                                           outcome: .rejected(reason: reason)))
                    continue
                }
                guard let offsets = deriveLineOffsets(base: result.lines, donorLines: candidateLines,
                                                      assessment: assessment) else {
                    decisions.append(.init(
                        source: candidate.source, component: .lineSync,
                        outcome: .rejected(reason: "derived line offsets are not a valid line sync")
                    ))
                    continue
                }
                for index in result.lines.indices {
                    result.lines[index].offsetMs = offsets[index]
                }
                result.lineSynced = true
                result.provenance[.lineSync] = ComponentProvenance(
                    source: candidate.source,
                    fetchedAt: candidate.fetchedAt,
                    note: "aligned via word stream: \(assessment.summary), "
                        + "anchored \(assessment.anchoredLineCount)/\(assessment.timedLineCount) lines"
                )
                appendCredit(candidate.source, dto: dto, to: &result)
                decisions.append(.init(source: candidate.source, component: .lineSync, outcome: .adopted))
                break
            }
        }

        // Rule 3 (wordSync): fill from the first candidate whose word
        // timing demonstrably belongs to the base's performance (the
        // full C1 gate, residual guard included), redistributed over
        // the base's own words. The redistribution anchors to line
        // starts: normally the base's own; when the base has none,
        // a donor can still supply its word sync as a PAIR with its
        // own line timing (audit A-2 — see the branch below).
        if !result.hasWordSync {
            if !result.hasLineSync {
                // Pair adoption (audit A-2): word sync used to die
                // here wholesale — every karaoke candidate was
                // rejected with "base has no line sync to re-anchor
                // to" whenever no lineSync had been adopted, even
                // when a donor's own record carried line timing and
                // word timing that agree with each other (device
                // log 2026-12-08-1112: the chain rejection behind
                // the precision rejections). Instead, the donor's
                // own line starts — read from its karaoke payload —
                // are derived onto the base's lines and adopted AS
                // the lineSync component, and the word timing is
                // redistributed over that anchor. The text stays
                // the base's. The identity judgement is the wordSync
                // gate minus the residual guard, which needs base
                // line times the base does not have; timing trust
                // comes from the donor's internal line/word
                // consistency plus the derived offsets' validity.
                // Precision applies in full here, as everywhere on
                // the wordSync side (user decision 2026-12-08).
                for candidate in candidates {
                    guard let karaoke = candidate.karaoke else { continue }
                    if CascadeLyrics.isPseudoWordSync(karaoke) {
                        decisions.append(.init(
                            source: candidate.source, component: .wordSync,
                            outcome: .rejected(reason: "line-start pseudo word sync is not a wordSync component")
                        ))
                        continue
                    }
                    guard CascadeLyrics.wordSyncIsValid(karaoke) else {
                        decisions.append(.init(source: candidate.source, component: .wordSync, outcome: .noComponent))
                        continue
                    }
                    let donor = CascadeLyrics.effectiveKaraoke(karaoke)
                    let donorLines = donor.lines.filter { !$0.isBackground }.map { line in
                        DonorLine(
                            text: line.plainText,
                            startMs: line.startMs,
                            words: donorWords(of: line)
                        )
                    }
                    let assessment = assessIdentity(base: result.lines, donorLines: donorLines)
                    if let reason = identityRejection(assessment, requireResidual: false) {
                        decisions.append(.init(source: candidate.source, component: .wordSync,
                                               outcome: .rejected(reason: reason)))
                        continue
                    }
                    let donorCascadeLines = donor.lines.filter { !$0.isBackground }.map {
                        CascadeLine(content: $0.plainText, offsetMs: $0.startMs)
                    }
                    guard let offsets = deriveLineOffsets(base: result.lines, donorLines: donorCascadeLines,
                                                          assessment: assessment) else {
                        decisions.append(.init(
                            source: candidate.source, component: .wordSync,
                            outcome: .rejected(reason: "could not derive anchor line offsets from the donor's own line timing")
                        ))
                        continue
                    }
                    // Adopt the derived offsets as the pair's line
                    // anchor; roll everything back if the word
                    // timing then cannot be redistributed over it.
                    let savedLines = result.lines
                    let savedLineSynced = result.lineSynced
                    let savedLineProvenance = result.provenance[.lineSync]
                    let savedCredits = result.credits
                    for index in result.lines.indices {
                        result.lines[index].offsetMs = offsets[index]
                    }
                    result.lineSynced = true
                    result.provenance[.lineSync] = ComponentProvenance(
                        source: candidate.source,
                        fetchedAt: candidate.fetchedAt,
                        note: "pair anchor for word sync (base had no line sync): derived from the donor's own line timing, "
                            + "aligned via word stream: \(assessment.summary), "
                            + "anchored \(assessment.anchoredLineCount)/\(assessment.timedLineCount) lines"
                    )
                    guard let redistributed = redistribute(base: result.lines, donorLines: donorLines,
                                                           assessment: assessment, donor: donor) else {
                        result.lines = savedLines
                        result.lineSynced = savedLineSynced
                        result.provenance[.lineSync] = savedLineProvenance
                        result.credits = savedCredits
                        decisions.append(.init(
                            source: candidate.source, component: .wordSync,
                            outcome: .rejected(reason: "no base line could be anchored to the donor's word timing")
                        ))
                        continue
                    }
                    appendCredit(candidate.source, dto: candidate.dto, to: &result)
                    decisions.append(.init(source: candidate.source, component: .lineSync, outcome: .adopted))
                    result.wordSync = redistributed.karaoke
                    var note = "redistributed over pair-adopted line anchor: \(assessment.summary)"
                    if !redistributed.unanchoredLines.isEmpty {
                        note += "; unanchored lines: \(redistributed.unanchoredLines.map(String.init).joined(separator: ","))"
                    }
                    result.provenance[.wordSync] = ComponentProvenance(
                        source: candidate.source,
                        fetchedAt: candidate.fetchedAt,
                        note: note
                    )
                    decisions.append(.init(source: candidate.source, component: .wordSync, outcome: .adopted))
                    break
                }
            } else {
                for candidate in candidates {
                    guard let karaoke = candidate.karaoke else {
                        decisions.append(.init(source: candidate.source, component: .wordSync, outcome: .noComponent))
                        continue
                    }
                    // The line-timing pseudo shape (audit B-2) is
                    // recorded as a rejection, not as "no component":
                    // the source DID publish a karaoke payload, and
                    // the log should say why it was not adopted, so a
                    // device session can tell "no word sync anywhere"
                    // apart from "pseudo blocked nothing — real word
                    // sync was adopted from a lower rank".
                    if CascadeLyrics.isPseudoWordSync(karaoke) {
                        decisions.append(.init(
                            source: candidate.source, component: .wordSync,
                            outcome: .rejected(reason: "line-start pseudo word sync is not a wordSync component")
                        ))
                        continue
                    }
                    guard CascadeLyrics.wordSyncIsValid(karaoke) else {
                        decisions.append(.init(source: candidate.source, component: .wordSync, outcome: .noComponent))
                        continue
                    }
                    let donor = CascadeLyrics.effectiveKaraoke(karaoke)
                    let donorLines = donor.lines.filter { !$0.isBackground }.map { line in
                        DonorLine(
                            text: line.plainText,
                            startMs: line.startMs,
                            words: donorWords(of: line)
                        )
                    }
                    let assessment = assessIdentity(base: result.lines, donorLines: donorLines)
                    if let reason = identityRejection(assessment, requireResidual: true) {
                        decisions.append(.init(source: candidate.source, component: .wordSync,
                                               outcome: .rejected(reason: reason)))
                        continue
                    }
                    guard let redistributed = redistribute(base: result.lines, donorLines: donorLines,
                                                           assessment: assessment, donor: donor) else {
                        decisions.append(.init(
                            source: candidate.source, component: .wordSync,
                            outcome: .rejected(reason: "no base line could be anchored to the donor's word timing")
                        ))
                        continue
                    }
                    result.wordSync = redistributed.karaoke
                    var note = "redistributed: \(assessment.summary)"
                    if !redistributed.unanchoredLines.isEmpty {
                        note += "; unanchored lines: \(redistributed.unanchoredLines.map(String.init).joined(separator: ","))"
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

    // MARK: - Word-stream identity (the C1 gate)

    /// One donor line as the identity gate sees it: its text, its
    /// start (when timed), and — for wordSync donors — its words with
    /// their own timings.
    struct DonorLine {
        var text: String
        var startMs: Int?
        var words: [DonorWord]?
    }

    struct DonorWord {
        var text: String
        var startMs: Int
        var endMs: Int
    }

    /// The gate's measurements for one base×donor pair, shared by the
    /// lineSync and wordSync rules and by the redistribution.
    struct IdentityAssessment {
        var recall: Double
        var precision: Double
        /// p95 of |line drift − median drift| over line pairs —
        /// text-matched pairs first, or, when no line text matched
        /// at all, pairs linked through anchored words (audit A-3);
        /// nil when either side lacks line times or nothing paired.
        var residualP95Ms: Double?
        /// Fraction of word-bearing base lines at least half anchored
        /// in the word-stream alignment.
        var coverage: Double
        /// Base word index → donor word index, from the alignment.
        var anchors: [Int: Int]
        /// Normalized base words, in stream order.
        var baseWords: [String]
        /// Base line index → its word range in the base stream.
        var baseLineWordRanges: [Range<Int>]
        /// Donor words in stream order (from the donor's word timing
        /// when present, else split from its line texts).
        var donorWords: [DonorWord]
        /// Base lines paired with the donor line of the same normalized
        /// text that their words align to: base index → donor start.
        var lineAnchors: [Int: Int]
        var anchoredLineCount: Int
        var timedLineCount: Int

        var summary: String {
            let resid = residualP95Ms.map { String(format: "%.0f", $0) } ?? "n/a"
            return String(
                format: "recall %.3f, precision %.3f, residual p95 %@ms, coverage %.3f",
                recall, precision, resid, coverage
            )
        }
    }

    /// A wordSync donor's words, regrouped from its syllables. A
    /// word boundary follows a syllable that does not glue to the
    /// next (`isPartOfWord == false`) OR whose text ends in
    /// whitespace: fragment donors (Spicy/LiriQo syllables) glue
    /// with the flag alone, while word-sized syllables from other
    /// providers carry trailing spaces (and line-level glue flags)
    /// and are words in their own right — the old fork's composite
    /// is the measured example of the second shape.
    static func donorWords(of line: KaraokeLineDto) -> [DonorWord] {
        var words: [DonorWord] = []
        var current: [KaraokeSyllableDto] = []
        func flush() {
            guard let first = current.first, let last = current.last else { return }
            words.append(DonorWord(text: current.plainText, startMs: first.startMs, endMs: last.endMs))
            current = []
        }
        for syllable in line.syllables {
            current.append(syllable)
            let endsWord = !syllable.isPartOfWord
                || (syllable.text.last?.isWhitespace ?? false)
            if endsWord { flush() }
        }
        flush()
        return words
    }

    /// Token-level normalization for stream building: lowercased,
    /// every non-alphanumeric character deleted (not split on), so a
    /// whitespace token stays one stream word — the same recipe the
    /// §4.4 simulation measured with (punctuation joins, e.g.
    /// "well-known" → "wellknown"; apostrophes vanish, "don't" →
    /// "dont"). Word boundaries come from whitespace alone.
    static func streamWord(_ token: String) -> String {
        token.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .joined()
    }

    /// Whitespace tokens of a line's raw text.
    static func lineTokens(_ text: String) -> [String] {
        text.split(whereSeparator: { $0.isWhitespace }).map(String.init)
    }

    static func assessIdentity(base: [CascadeLine], donorLines: [DonorLine]) -> IdentityAssessment {
        // Base word stream: tokens of every line, normalized; tokens
        // that normalize to nothing (♪, "(2x)" keeps "2x") drop out.
        var baseWords: [String] = []
        var baseLineWordRanges: [Range<Int>] = []
        for line in base {
            let start = baseWords.count
            for token in lineTokens(line.content) {
                let word = streamWord(token)
                if !word.isEmpty { baseWords.append(word) }
            }
            baseLineWordRanges.append(start..<baseWords.count)
        }

        // Donor word stream: real word timings when the donor carries
        // them, else its line texts tokenized (times unused then).
        // Each word also remembers the donor line it came from, for
        // the line pairing and the residual fallback below.
        var donorWords: [DonorWord] = []
        var donorWordLines: [Int] = []
        for (lineIndex, line) in donorLines.enumerated() {
            if let words = line.words {
                donorWords.append(contentsOf: words)
                donorWordLines.append(contentsOf: [Int](repeating: lineIndex, count: words.count))
            } else {
                for token in lineTokens(line.text) {
                    donorWords.append(DonorWord(text: token, startMs: line.startMs ?? 0, endMs: line.startMs ?? 0))
                    donorWordLines.append(lineIndex)
                }
            }
        }
        let donorStream = donorWords.map { streamWord($0.text) }.filter { !$0.isEmpty }
        // Rebuild donorWords in lockstep with the filtered stream:
        // words that normalize to nothing cannot anchor anything.
        var timedDonorWords: [DonorWord] = []
        var timedDonorWordLines: [Int] = []
        for (index, word) in donorWords.enumerated() where !streamWord(word.text).isEmpty {
            timedDonorWords.append(word)
            timedDonorWordLines.append(donorWordLines[index])
        }

        // Bag-of-words identity.
        var baseCounts: [String: Int] = [:]
        for word in baseWords { baseCounts[word, default: 0] += 1 }
        var donorCounts: [String: Int] = [:]
        for word in donorStream { donorCounts[word, default: 0] += 1 }
        var intersection = 0
        for (word, count) in baseCounts {
            intersection += min(count, donorCounts[word] ?? 0)
        }
        let recall = baseWords.isEmpty ? 0 : Double(intersection) / Double(baseWords.count)
        let precision = donorStream.isEmpty ? 0 : Double(intersection) / Double(donorStream.count)

        // Sequence alignment (difflib-style matching blocks) for the
        // anchors and the coverage.
        let anchors = wordAnchors(base: baseWords, donor: donorStream)
        var coveredLines = 0
        var wordBearingLines = 0
        for range in baseLineWordRanges where !range.isEmpty {
            wordBearingLines += 1
            let anchored = range.filter { anchors[$0] != nil }.count
            if anchored * 2 >= range.count { coveredLines += 1 }
        }
        let coverage = wordBearingLines == 0 ? 0 : Double(coveredLines) / Double(wordBearingLines)

        // Line pairing by exact normalized line text for the residual
        // guard and offset derivation. The word alignment says which
        // of several equal lines it is: taking the first unused one
        // gave a refrain the time of another when either side leaves
        // one out, and every line after it was dragged along.
        let donorKeys = donorLines.map { line in
            lineTokens(line.text).map(streamWord).filter { !$0.isEmpty }.joined(separator: " ")
        }
        var lineAnchors: [Int: Int] = [:]
        var drifts: [Double] = []
        var usedDonor = Set<Int>()
        for (index, line) in base.enumerated() {
            let key = lineTokens(line.content).map(streamWord).filter { !$0.isEmpty }.joined(separator: " ")
            guard !key.isEmpty,
                  let anchor = baseLineWordRanges[index].lazy.compactMap({ anchors[$0] }).first else { continue }
            let donorIndex = timedDonorWordLines[anchor]
            guard donorKeys[donorIndex] == key,
                  let donorStart = donorLines[donorIndex].startMs,
                  usedDonor.insert(donorIndex).inserted else { continue }
            lineAnchors[index] = donorStart
            if let baseStart = line.offsetMs {
                drifts.append(Double(donorStart - baseStart))
            }
        }
        // Residual fallback (audit A-3): when no line's text matched
        // exactly — so the pairing above produced no drifts — but
        // the word-stream alignment did anchor words, pair base
        // lines with donor lines through those anchors and measure
        // the same drift distribution over the pairs. Without this,
        // a same-performance pair whose line segmentation AND
        // wording both differ was rejected for "no text-matched
        // lines" despite a passing word-stream identity.
        if drifts.isEmpty, !anchors.isEmpty {
            var baseLineOfWord: [Int] = []
            for (lineIndex, range) in baseLineWordRanges.enumerated() {
                baseLineOfWord.append(contentsOf: [Int](repeating: lineIndex, count: range.count))
            }
            var seenPairs = Set<[Int]>()
            for (baseWord, donorWord) in anchors {
                guard baseWord < baseLineOfWord.count,
                      let donorLineStart = donorLines[timedDonorWordLines[donorWord]].startMs,
                      let baseStart = base[baseLineOfWord[baseWord]].offsetMs else { continue }
                if seenPairs.insert([baseLineOfWord[baseWord], donorLineStart]).inserted {
                    drifts.append(Double(donorLineStart - baseStart))
                }
            }
        }
        var residualP95: Double?
        if !drifts.isEmpty {
            let sorted = drifts.sorted()
            let median = sorted.count % 2 == 1
                ? sorted[sorted.count / 2]
                : (sorted[sorted.count / 2 - 1] + sorted[sorted.count / 2]) / 2
            let residuals = drifts.map { abs($0 - median) }.sorted()
            residualP95 = residuals[min(residuals.count - 1, Int(Double(residuals.count) * 0.95))]
        }

        return IdentityAssessment(
            recall: recall,
            precision: precision,
            residualP95Ms: residualP95,
            coverage: coverage,
            anchors: anchors,
            baseWords: baseWords,
            baseLineWordRanges: baseLineWordRanges,
            donorWords: timedDonorWords,
            lineAnchors: lineAnchors,
            anchoredLineCount: lineAnchors.count,
            timedLineCount: base.count
        )
    }

    /// Why the C1 gate refuses this donor, or nil when it passes.
    /// The residual guard applies only when both sides carry line
    /// times (wordSync); an unsynced base is judged on text alone
    /// (the simulation's unsynced finding, §4.4). The precision
    /// requirement applies to wordSync only: lineSync adoption
    /// (requirePrecision == false) is judged on recall + coverage,
    /// because precision punishes an abridged base text rather than
    /// a different edition (§4.4, user decision 2026-12-08).
    static func identityRejection(_ assessment: IdentityAssessment, requireResidual: Bool,
                                  requirePrecision: Bool = true) -> String? {
        if assessment.recall < minWordStreamIdentity {
            return String(format: "word stream recall %.3f below %.2f (different edition or performance)",
                          assessment.recall, minWordStreamIdentity)
        }
        if requirePrecision, assessment.precision < minWordStreamIdentity {
            return String(format: "word stream precision %.3f below %.2f (different edition or performance)",
                          assessment.precision, minWordStreamIdentity)
        }
        if requireResidual {
            guard let residual = assessment.residualP95Ms else {
                return "no text-matched lines to verify timing against"
            }
            if residual > Double(maxResidualP95Ms) {
                return String(format: "re-anchor residual p95 %.0fms exceeds %dms (different performance or edit)",
                              residual, maxResidualP95Ms)
            }
        }
        if assessment.coverage < minBaseLineCoverage {
            return String(format: "base line coverage %.3f below %.2f (donor lacks whole lines)",
                          assessment.coverage, minBaseLineCoverage)
        }
        return nil
    }

    /// difflib's sequence matching, reduced to what the gate needs:
    /// the anchor pairs of the recursive longest matching blocks
    /// (autojunk off). Word streams are song-sized (≤ a few thousand
    /// words), so the straightforward b2j walk is fast enough.
    static func wordAnchors(base: [String], donor: [String]) -> [Int: Int] {
        var b2j: [String: [Int]] = [:]
        for (index, word) in donor.enumerated() { b2j[word, default: []].append(index) }
        var anchors: [Int: Int] = [:]

        func longestMatch(_ alo: Int, _ ahi: Int, _ blo: Int, _ bhi: Int) -> (Int, Int, Int) {
            var best = (alo, blo, 0)
            var j2len: [Int: Int] = [:]
            for i in alo..<ahi {
                var newJ2len: [Int: Int] = [:]
                for j in b2j[base[i]] ?? [] where j >= blo && j < bhi {
                    let length = (j2len[j - 1] ?? 0) + 1
                    newJ2len[j] = length
                    if length > best.2 { best = (i - length + 1, j - length + 1, length) }
                }
                j2len = newJ2len
            }
            return best
        }

        func match(_ alo: Int, _ ahi: Int, _ blo: Int, _ bhi: Int) {
            let (ai, bj, size) = longestMatch(alo, ahi, blo, bhi)
            guard size > 0 else { return }
            if alo < ai && blo < bj { match(alo, ai, blo, bj) }
            for offset in 0..<size { anchors[ai + offset] = bj + offset }
            if ai + size < ahi && bj + size < bhi { match(ai + size, ahi, bj + size, bhi) }
        }

        match(0, base.count, 0, donor.count)
        return anchors
    }

    // MARK: - Line-offset derivation (lineSync adoption)

    /// Per-base-line offsets from the donor's line starts: text-matched
    /// lines take the donor's start directly; the rest interpolate by
    /// word-stream position between the neighbouring anchors (flat
    /// outside the anchored range). The result is clamped monotonic,
    /// so when every line matches — the old positional case — this is
    /// exactly the donor's offsets.
    ///
    /// When NO line's text matched exactly (audit A-3), the anchor
    /// points come from the word-stream alignment instead: each
    /// anchored word contributes its donor time at its base-stream
    /// position, and a line's offset interpolates the donor time at
    /// the line's first word. A line's first word starts within a
    /// fraction of a second of the line itself, so the derived
    /// offsets stay honest; the identity gate has already judged
    /// the pair the same performance before this runs.
    static func deriveLineOffsets(base: [CascadeLine], donorLines: [CascadeLine],
                                  assessment: IdentityAssessment) -> [Int]? {
        // Word position of each base line: the index of its first
        // stream word (wordless lines ride on the previous line's).
        var positions: [Int] = []
        var lastPosition = 0
        for range in assessment.baseLineWordRanges {
            if !range.isEmpty { lastPosition = range.lowerBound }
            positions.append(lastPosition)
        }
        var anchorPoints: [(position: Int, start: Int)] = []
        if !assessment.lineAnchors.isEmpty {
            anchorPoints = assessment.lineAnchors
                .map { (position: positions[$0.key], start: $0.value) }
                .sorted { $0.position < $1.position }
        } else if !assessment.anchors.isEmpty {
            anchorPoints = assessment.anchors
                .map { (position: $0.key, start: assessment.donorWords[$0.value].startMs) }
                .sorted { $0.position < $1.position }
        }
        guard let first = anchorPoints.first, let last = anchorPoints.last else { return nil }

        var offsets: [Int] = []
        for index in base.indices {
            let position = positions[index]
            if position <= first.position {
                offsets.append(first.start)
            } else if position >= last.position {
                offsets.append(last.start)
            } else {
                let upper = anchorPoints.first { $0.position >= position }!
                let lower = anchorPoints.last { $0.position <= position }!
                if upper.position == lower.position {
                    offsets.append(upper.start)
                } else {
                    let fraction = Double(position - lower.position) / Double(upper.position - lower.position)
                    offsets.append(lower.start + Int(fraction * Double(upper.start - lower.start)))
                }
            }
        }
        for index in offsets.indices where index > 0 && offsets[index] < offsets[index - 1] {
            offsets[index] = offsets[index - 1]
        }
        let candidate = zip(base, offsets).map { CascadeLine(content: $0.0.content, offsetMs: $0.1) }
        guard CascadeLyrics.lineSyncIsValid(candidate) else { return nil }
        return offsets
    }

    // MARK: - Redistribution (wordSync adoption)

    /// Re-times the base's own words with the donor's word timing,
    /// following the simulation's verified procedure (overnight A §5):
    /// per base line, the first anchored word sets the line's shift
    /// (base line start − donor word start) and every anchored word
    /// in the line moves by it; unanchored words interpolate linearly
    /// between their nearest timed neighbours (at the stream's edges
    /// they fall back to their line start — the pseudo treatment —
    /// and the lines they belong to are reported as unanchored); the
    /// whole stream is then clamped monotonic and each word ends
    /// where the next begins, except the last one of a line, which
    /// keeps the donor's length so that a pause stays a pause. The
    /// base's text and line starts are never modified — the output is
    /// built over the base's words.
    static func redistribute(base: [CascadeLine], donorLines: [DonorLine],
                             assessment: IdentityAssessment, donor: KaraokeLyricsDto)
        -> (karaoke: KaraokeLyricsDto, unanchoredLines: [Int])? {
        let baseWords = assessment.baseWords
        let donorWords = assessment.donorWords
        guard !baseWords.isEmpty, !donorWords.isEmpty else { return nil }

        var assigned = [Int?](repeating: nil, count: baseWords.count)
        var unanchoredLines: [Int] = []
        var anyAnchoredLine = false
        for (lineIndex, range) in assessment.baseLineWordRanges.enumerated() {
            let anchored = range.filter { assessment.anchors[$0] != nil }
            guard let firstAnchor = anchored.first,
                  let donorIndex = assessment.anchors[firstAnchor] else {
                if !range.isEmpty { unanchoredLines.append(lineIndex) }
                continue
            }
            anyAnchoredLine = true
            let lineStart = base[lineIndex].offsetMs ?? 0
            let shift = lineStart - donorWords[donorIndex].startMs
            for wordIndex in anchored {
                assigned[wordIndex] = donorWords[assessment.anchors[wordIndex]!].startMs + shift
            }
        }
        guard anyAnchoredLine else { return nil }

        // Interpolate the words no anchor reached.
        for index in baseWords.indices where assigned[index] == nil {
            let lineIndex = assessment.baseLineWordRanges.firstIndex { $0.contains(index) } ?? 0
            let lineStart = base[lineIndex].offsetMs ?? 0
            let previous = (0..<index).reversed().first { assigned[$0] != nil }
            let next = (index + 1..<baseWords.count).first { assigned[$0] != nil }
            switch (previous, next) {
            case let (prev?, next?):
                let fraction = Double(index - prev) / Double(next - prev)
                assigned[index] = assigned[prev]! + Int(fraction * Double(assigned[next]! - assigned[prev]!))
            case let (prev?, nil):
                assigned[index] = max(assigned[prev]!, lineStart)
            case (nil, .some), (nil, nil):
                assigned[index] = lineStart
            }
        }

        // Monotonic clamp over the whole stream.
        var starts = assigned.map { $0 ?? 0 }
        for index in starts.indices where index > 0 && starts[index] < starts[index - 1] {
            starts[index] = starts[index - 1]
        }

        // One syllable per base word, over the base's own tokens.
        var lines: [KaraokeLineDto] = []
        for (lineIndex, baseLine) in base.enumerated() {
            let range = assessment.baseLineWordRanges[lineIndex]
            let tokens = lineTokens(baseLine.content).filter { !streamWord($0).isEmpty }
            var syllables: [KaraokeSyllableDto] = []
            for (offset, token) in tokens.enumerated() {
                let wordIndex = range.lowerBound + offset
                let start = starts[wordIndex]
                var end = wordIndex + 1 < starts.count ? starts[wordIndex + 1] : start + 300
                if offset == tokens.count - 1, let donorIndex = assessment.anchors[wordIndex] {
                    let length = donorWords[donorIndex].endMs - donorWords[donorIndex].startMs
                    if length > 0 { end = wordIndex + 1 < starts.count ? min(end, start + length) : start + length }
                }
                syllables.append(KaraokeSyllableDto(
                    text: token, startMs: start, endMs: max(end, start), isPartOfWord: false
                ))
            }
            let lineStart = syllables.first?.startMs ?? (baseLine.offsetMs ?? 0)
            let lineEnd = syllables.last?.endMs ?? lineStart
            lines.append(KaraokeLineDto(syllables: syllables, startMs: lineStart, endMs: lineEnd))
        }

        var karaoke = donor
        karaoke.lines = lines
        return (karaoke, unanchoredLines)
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
