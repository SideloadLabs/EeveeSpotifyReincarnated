import Foundation

func check(_ value: Bool, _ message: String) {
    if !value { fatalError(message) }
}

// Real record excerpt: ONE OK ROCK "Stand Out Fit In" as LRCLIB serves
// it (lyricsfile with hasWordSync). The file's line starts sit a
// fraction of a second after the synced LRC's, which is the measured
// norm — the builder re-anchors each line's words to the LRC start.
let lyricsfile = #"""
version: '1.0'
metadata:
  title: Stand Out Fit In
  artist: ONE OK ROCK
  duration_ms: 215000
  instrumental: false
  language: en
lines:
- text: I know they don't like me that much
  start_ms: 14910
  end_ms: 18520
  words:
  - text: 'I '
    start_ms: 14910
  - text: 'know '
    start_ms: 15152
  - text: 'they '
    start_ms: 15369
  - text: 'don''t '
    start_ms: 15583
  - text: 'like '
    start_ms: 15840
  - text: 'me '
    start_ms: 16318
  - text: 'that '
    start_ms: 17037
  - text: much
    start_ms: 17490
- text: Guess that I don't dress how they want
  start_ms: 18680
  end_ms: 22448
  words:
  - text: 'Guess '
    start_ms: 18680
  - text: 'that '
    start_ms: 18967
  - text: 'I '
    start_ms: 19313
  - text: 'don''t '
    start_ms: 19427
  - text: 'dress '
    start_ms: 19656
  - text: 'how '
    start_ms: 20171
  - text: 'they '
    start_ms: 20860
  - text: want
    start_ms: 21317
- text: I just wanna be myself, I can't be someone else
  start_ms: 22570
  end_ms: 29873
  words:
  - text: 'I '
    start_ms: 22570
  - text: 'just '
    start_ms: 22798
- text: Try to colour inside their lines
  start_ms: 30090
  end_ms: 33722
  words:
  - text: 'Try '
    start_ms: 30090
"""#

// The record's own synced LRC starts: the first two lines pair with
// the file's first two lines exactly.
let paired = KaraokeLyricsDto.lyricsfile(lyricsfile, timedLines: [
    (startMs: 14330, text: "I know they don't like me that much"),
    (startMs: 18140, text: "Guess that I don't dress how they want")
])
check(paired != nil, "the real record's pairing lines were rejected")
check(paired!.lines.count == 2, "expected one karaoke line per timed line")
check(paired!.providerName == "LRCLIB", "the karaoke is not credited to LRCLIB")

let firstLine = paired!.lines[0]
check(firstLine.syllables.count == 8, "expected the file's 8 word timings to survive")
check(firstLine.plainText == "I know they don't like me that much",
      "the syllables do not reconstruct the line text")
// Re-anchoring: the file starts the line at 14910, the LRC at 14330,
// so every word shifts by -580 and the first word starts at the LRC
// line's start. A word ends where the next word starts.
check(firstLine.syllables[0].startMs == 14330, "the first word was not re-anchored to the LRC start")
check(firstLine.syllables[1].startMs == 14572, "the second word kept the file's unshifted start")
check(firstLine.syllables[0].endMs == firstLine.syllables[1].startMs, "a word does not end where the next starts")
check(firstLine.syllables.last!.endMs == firstLine.endMs, "the last word does not end at the line's end")

// The same record's next LRC lines are the measured divergence case:
// the LRC splits the file's merged line in two and spells "color"
// where the file has "colour". Only 2 of these 5 timed lines pair,
// below the half threshold, so the builder declines rather than
// guess — the caller falls back to the line-synced fill.
let diverged = KaraokeLyricsDto.lyricsfile(lyricsfile, timedLines: [
    (startMs: 14330, text: "I know they don't like me that much"),
    (startMs: 18140, text: "Guess that I don't dress how they want"),
    (startMs: 21750, text: "I just wanna be myself"),
    (startMs: 24660, text: "I can't be someone else"),
    (startMs: 29830, text: "Try to color inside their lines")
])
check(diverged == nil, "a mostly-unpaired record was adopted")

// A wordless line inside a word-synced track (an LRC-only line the
// file does not have) is pseudo-filled line-style, so publishing word
// karaoke leaves no hole: its words carry the line's start as both
// start and end.
let withHole = KaraokeLyricsDto.lyricsfile(lyricsfile, timedLines: [
    (startMs: 14330, text: "I know they don't like me that much"),
    (startMs: 16500, text: "An ad-lib the file skips"),
    (startMs: 18140, text: "Guess that I don't dress how they want")
])
check(withHole != nil, "a track with one LRC-only line was rejected")
check(withHole!.lines.count == 3, "the wordless line was dropped instead of filled")
let hole = withHole!.lines[1]
check(hole.plainText == "An ad-lib the file skips", "the filled line lost its text")
check(hole.syllables.allSatisfy { $0.startMs == 16500 && $0.endMs == 16500 },
      "the filled line's words are not line-style pseudo syllables")

// A file without any word timings is not karaoke at all.
let wordless = KaraokeLyricsDto.lyricsfile("""
lines:
- text: One line only
  start_ms: 1000
  end_ms: 2000
""", timedLines: [(startMs: 1000, text: "One line only")])
check(wordless == nil, "a wordless lyricsfile produced karaoke")

// Empty input is a miss, not a crash.
check(KaraokeLyricsDto.lyricsfile("", timedLines: [(startMs: 0, text: "x")]) == nil,
      "an empty lyricsfile produced karaoke")

print("LyricsfileKaraoke: all checks passed")
