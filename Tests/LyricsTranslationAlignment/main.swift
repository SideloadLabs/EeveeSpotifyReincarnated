import Foundation

var logged: [String] = []
func writeDebugLog(_ message: String) { logged.append(message) }

func check(_ value: Bool, _ message: String) {
    if !value { fatalError(message) }
}

// An exactly aligned translation is adopted, in body order.
check(LyricsTranslationAlignment.alignedLines(
    translationTimed: [(startMs: 1000, text: "一"), (startMs: 3000, text: "二"), (startMs: 5200, text: "三")],
    bodyOffsetsMs: [1000, 3000, 5200]
) == ["一", "二", "三"], "an exactly aligned translation was rejected or reordered")

// The measured genuine case (米津玄師 "Lemon" via qq_portato): the
// translation's centisecond LRC stamps sit 1, 2 and 8ms before the
// body's word-timing offsets. The old verbatim rule rejected this
// outright; the tolerance pairing adopts it.
check(LyricsTranslationAlignment.alignedLines(
    translationTimed: [(startMs: 25130, text: "甲"), (startMs: 26440, text: "乙"), (startMs: 30480, text: "丙")],
    bodyOffsetsMs: [25131, 26442, 30488]
) == ["甲", "乙", "丙"], "a genuine translation with 1-8ms drift was rejected")

// Drift exactly at the tolerance is adopted; one millisecond beyond
// it on any single line rejects the whole translation.
check(LyricsTranslationAlignment.alignedLines(
    translationTimed: [(startMs: 1000, text: "a"), (startMs: 3000, text: "b")],
    bodyOffsetsMs: [1025, 3025]
) == ["a", "b"], "a translation at the tolerance boundary was rejected")
check(LyricsTranslationAlignment.alignedLines(
    translationTimed: [(startMs: 1000, text: "a"), (startMs: 3000, text: "b")],
    bodyOffsetsMs: [1025, 3026]
) == nil, "a translation 1ms beyond the tolerance was adopted")

// A different song's translation (same line count, timing structure
// seconds away) stays rejected by orders of magnitude.
check(LyricsTranslationAlignment.alignedLines(
    translationTimed: [(startMs: 8000, text: "a"), (startMs: 15000, text: "b"), (startMs: 23000, text: "c")],
    bodyOffsetsMs: [1000, 3000, 5200]
) == nil, "a different song's translation was adopted")

// A count mismatch stays rejected however close the stamps are:
// pairing would be a guess about which lines were omitted.
check(LyricsTranslationAlignment.alignedLines(
    translationTimed: [(startMs: 1000, text: "a"), (startMs: 3000, text: "b")],
    bodyOffsetsMs: [1000, 3000, 5200]
) == nil, "a count-mismatched translation was adopted")

// Duplicated translation timestamps make pairing ambiguous: rejected.
check(LyricsTranslationAlignment.alignedLines(
    translationTimed: [(startMs: 1000, text: "a"), (startMs: 1000, text: "b")],
    bodyOffsetsMs: [1000, 3000]
) == nil, "a translation with duplicate timestamps was adopted")

// A body line without an offset cannot be paired: rejected.
check(LyricsTranslationAlignment.alignedLines(
    translationTimed: [(startMs: 1000, text: "a"), (startMs: 3000, text: "b")],
    bodyOffsetsMs: [1000, nil]
) == nil, "a translation was adopted against an offset-less body line")

// No timed translation at all: rejected (plain-text translations are
// the caller's separate, deliberate exclusion).
check(LyricsTranslationAlignment.alignedLines(
    translationTimed: [],
    bodyOffsetsMs: [1000, 3000]
) == nil, "an empty translation was adopted")

// Stamps listed out of order in the file still pair by timestamp
// order, and the result comes back in body order.
check(LyricsTranslationAlignment.alignedLines(
    translationTimed: [(startMs: 30480, text: "丙"), (startMs: 25130, text: "甲"), (startMs: 26440, text: "乙")],
    bodyOffsetsMs: [25131, 26442, 30488]
) == ["甲", "乙", "丙"], "an out-of-order translation was rejected or mispaired")

// Body offsets out of order: pairing is by timestamp, and the lines
// are scattered back into the body's own order.
check(LyricsTranslationAlignment.alignedLines(
    translationTimed: [(startMs: 25130, text: "甲"), (startMs: 26440, text: "乙"), (startMs: 30480, text: "丙")],
    bodyOffsetsMs: [30488, 25131, 26442]
) == ["丙", "甲", "乙"], "translation lines were not returned in body order")

// End to end with the verification gate: a drifted sheet whose lines
// are the original lyrics again now passes alignment, and must still
// be dropped by LyricsTranslationVerification — the tolerance widens
// WHEN lines pair, never WHAT text may be adopted.
let englishBody = [
    "We were sitting down under the moonlight",
    "It was kind of cold at twelve o'clock midnight",
    "I remember when you held me from behind"
]
let rebroadcast = LyricsTranslationAlignment.alignedLines(
    translationTimed: [
        (startMs: 25130, text: englishBody[0]),
        (startMs: 26440, text: englishBody[1]),
        (startMs: 30480, text: englishBody[2])
    ],
    bodyOffsetsMs: [25131, 26442, 30488]
)
check(rebroadcast == englishBody, "the drifted rebroadcast sheet did not pair as expected")
check(LyricsTranslationVerification.verified(
    rebroadcast.map { LyricsTranslationDto(languageCode: "ja", lines: $0) },
    originalLines: englishBody
) == nil, "a drifted rebroadcast of the original lyrics survived both layers")

print("LyricsTranslationAlignment: all checks passed")
