import Foundation

// Host substitutes for the parts of the app the merger only passes along.
extension String { var localized: String { self } }
struct LyricsDto {
    var lines: [LyricsLineDto]
    var timeSynced: Bool
    var romanization: LyricsRomanizationStatus = .original
    var translation: LyricsTranslationDto? = nil
    var providerCredit: String? = nil
}
extension KaraokeLyricsDto {
    static func lineSynced(from dto: LyricsDto, providerName: String?) -> KaraokeLyricsDto? { nil }
}

var failures = 0
func check(_ value: Bool, _ message: String) {
    print(value ? "ok  " : "FAIL", message)
    if !value { failures += 1 }
}

typealias Timed = (text: String, ms: Int)

func base(_ lines: [String], _ times: [Int]? = nil) -> CascadeLyrics {
    let official = ComponentProvenance(source: .spotifyOfficial, fetchedAt: Date(), note: nil)
    var lyrics = CascadeLyrics(trackId: "track")
    lyrics.lines = lines.enumerated().map { CascadeLine(content: $0.element, offsetMs: times?[$0.offset]) }
    lyrics.provenance[.text] = official
    if times != nil {
        lyrics.lineSynced = true
        lyrics.provenance[.lineSync] = official
    }
    return lyrics
}

func lineSynced(_ lines: [Timed]) -> CascadeCandidate {
    let dto = LyricsDto(lines: lines.map { LyricsLineDto(content: $0.text, offsetMs: $0.ms) }, timeSynced: true)
    return CascadeCandidate(source: .lrclib, fetchedAt: Date(), dto: dto, karaoke: nil)
}

/// Every word lasts 300 ms.
func wordSynced(_ lines: [Timed]) -> CascadeCandidate {
    let karaoke = lines.map { line -> KaraokeLineDto in
        let syllables = line.text.split(separator: " ").enumerated().map {
            KaraokeSyllableDto(text: String($0.element), startMs: line.ms + $0.offset * 300,
                               endMs: line.ms + ($0.offset + 1) * 300, isPartOfWord: false)
        }
        return KaraokeLineDto(syllables: syllables, startMs: line.ms, endMs: syllables.last!.endMs)
    }
    return CascadeCandidate(source: .spicylyrics, fetchedAt: Date(), dto: nil,
                            karaoke: KaraokeLyricsDto(lines: karaoke, songWriters: []))
}

let refrain = "sing it again with me tonight"
let song: [Timed] = [
    ("morning comes across the river", 10_000), ("i was waiting by the door", 14_000), (refrain, 18_000),
    ("nobody told the summer to leave", 30_000), ("so we kept the windows open", 34_000), (refrain, 38_000),
    ("ten years later the house is quiet", 60_000), ("and the river still runs slow", 64_000), (refrain, 68_000),
    ("every road i took led home", 90_000), ("every letter found its way", 94_000), (refrain, 98_000),
]
func offsets(_ lyrics: CascadeLyrics) -> [Int?] { lyrics.lines.map(\.offsetMs) }

// The same lines on both sides: the times of the donor, one by one.
var merged = CascadeMerger.merge(base: base(song.map(\.text)), candidates: [lineSynced(song)])
check(offsets(merged) == song.map(\.ms), "same lines: \(offsets(merged))")

// The base writes the refrain down only at the end.
let abridged = song.enumerated().filter { $0.element.text != refrain || $0.offset == song.count - 1 }.map(\.element)
merged = CascadeMerger.merge(base: base(abridged.map(\.text)), candidates: [lineSynced(song)])
check(offsets(merged) == abridged.map(\.ms), "refrain only at the end of the base: \(offsets(merged))")

// The donor leaves one short line out that the base repeats.
let shout = "hey hey"
let long = [song[0], (shout, 12_500)] + song[1...] + [(shout, 104_000)]
let donor = long.enumerated().filter { $0.offset != 1 }.map(\.element)
merged = CascadeMerger.merge(base: base(long.map(\.text)), candidates: [lineSynced(donor)])
let got = offsets(merged).compactMap { $0 }
check(got.count == long.count && zip(got, long).enumerated().allSatisfy { $0.offset == 1 || $0.element.0 == $0.element.1.ms },
      "line missing in the donor: \(got)")
check(got.count > 2 && got[1] >= got[0] && got[1] <= got[2], "the missing line stays between its neighbours")

// Word times: the last word of a line does not stretch over the pause after it.
let times = song.map(\.ms)
merged = CascadeMerger.merge(base: base(song.map(\.text), times), candidates: [wordSynced(song)])
let lines = merged.wordSync?.lines ?? []
check(lines.count == song.count, "word times adopted")
if lines.count == song.count {
    check(lines.map(\.startMs) == times, "line starts kept")
    check(lines[2].endMs == 18_000 + 6 * 300, "pause after the refrain kept: line ends at \(lines[2].endMs)")
    check(lines[11].endMs == 98_000 + 6 * 300, "last line ends with its last word: \(lines[11].endMs)")
    check(lines.allSatisfy { line in zip(line.syllables, line.syllables.dropFirst()).allSatisfy { $0.endMs == $1.startMs } },
          "no holes inside a line")
}

// Word times with the abridged refrain are still judged on the right lines, and another performance is still refused.
let slower = song.map { Timed($0.text, $0.ms * 13 / 10) }
merged = CascadeMerger.merge(base: base(song.map(\.text), times), candidates: [wordSynced(slower)])
check(!merged.hasWordSync, "slower performance refused")

print(failures == 0 ? "CascadeMerger: all passed" : "CascadeMerger: \(failures) failed")
exit(failures == 0 ? 0 : 1)
