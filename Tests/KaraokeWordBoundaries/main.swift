import Foundation

func check(_ value: Bool, _ message: String) {
    if !value { fatalError(message) }
}

func units(_ texts: [String]) -> [KaraokeSyllableDto] {
    texts.enumerated().map { index, text in
        KaraokeSyllableDto(text: text, startMs: index * 100, endMs: index * 100 + 100, isPartOfWord: false)
    }
}

func words(_ syllables: [KaraokeSyllableDto]) -> [String] {
    KaraokeLineDto(syllables: syllables, startMs: 0, endMs: 0).words
        .map { $0.map(\.text).joined() }
}

// Character-timed units (the screenshot case): every letter arrived
// as its own "word", so the view put its inter-word gap between
// letters and the spaces vanished. The line text restores them.
let letters = units("Shootlowaimhigh".map(String.init))
    .markingWordBoundaries(lineText: "Shoot low aim high")
check(words(letters) == ["Shoot", "low", "aim", "high"],
      "character units were not regrouped into words: \(words(letters))")
check(letters.plainText == "Shoot low aim high",
      "plain text lost its spaces: \(letters.plainText)")

// Syllable-timed units regroup the same way, punctuation included.
let syllables = units(["Good", "girls", "don", "'", "t", "fight"])
    .markingWordBoundaries(lineText: "Good girls don't fight")
check(words(syllables) == ["Good", "girls", "don't", "fight"],
      "syllable units were not regrouped: \(words(syllables))")

// Whole-word units keep their boundaries.
let wholeWords = units(["White", "face", "tan", "skin"])
    .markingWordBoundaries(lineText: "White face tan skin")
check(words(wholeWords) == ["White", "face", "tan", "skin"],
      "whole-word units changed grouping: \(words(wholeWords))")

// Japanese without spaces stays one glued run (the view's CJK
// splitter wraps it); a space in the line is a boundary.
let japanese = units(["立", "ち", "上", "が", "れ"])
    .markingWordBoundaries(lineText: "立ち上がれ")
check(words(japanese) == ["立ち上がれ"],
      "unspaced Japanese was split: \(words(japanese))")
let japaneseSpaced = units(["立", "ち", "上", "が", "れ"])
    .markingWordBoundaries(lineText: "立ち 上がれ")
check(words(japaneseSpaced) == ["立ち", "上がれ"],
      "spaced Japanese lost its boundary: \(words(japaneseSpaced))")

// No line text: whitespace embedded in the units themselves
// (enhanced-LRC / lyricsfile segments) marks the boundaries.
let embedded = units(["Shoot", "low ", "aim", "high"])
    .markingWordBoundaries(lineText: nil)
// Only the boundary the whitespace actually marks is restored;
// the unmarked joins stay glued rather than inventing spaces.
check(words(embedded) == ["Shootlow", "aimhigh"],
      "embedded whitespace was mishandled: \(words(embedded))")
check(embedded[1].isPartOfWord == false, "trailing space did not end the word")
check(embedded[0].isPartOfWord == true, "unit before a spaced unit was not glued")

// A line text that does not match the units (different script or
// wording) leaves the provider's flags alone.
let mismatched = units(["Hel", "lo"]).markingWordBoundaries(lineText: "こんにちは")
check(mismatched.allSatisfy { !$0.isPartOfWord },
      "mismatched line text rewrote the flags")

print("KaraokeWordBoundaries: all checks passed")
