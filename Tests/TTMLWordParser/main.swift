import Foundation

extension String {
    static func ~= (lhs: String, rhs: String) -> Bool {
        lhs.range(of: rhs, options: .regularExpression) != nil
    }
}

func check(_ value: Bool, _ message: String) {
    if !value { fatalError(message) }
}

check(TTMLWordParser.milliseconds(from: "0:01.500") == 1500, "mm:ss.fff")
check(TTMLWordParser.milliseconds(from: "1:02:03.5") == 3_723_500, "h:mm:ss.f")
check(TTMLWordParser.milliseconds(from: "12.5s") == 12_500, "seconds suffix")
check(TTMLWordParser.milliseconds(from: "300ms") == 300, "milliseconds suffix")
check(TTMLWordParser.milliseconds(from: "abc") == nil, "garbage must be nil")
check(TTMLWordParser.milliseconds(from: nil) == nil, "nil must be nil")

let ttml = """
<tt xmlns="http://www.w3.org/ns/ttml" xmlns:ttm="http://www.w3.org/ns/ttml#metadata"><body><div>
<p begin="0:01.000" end="0:03.000" ttm:agent="v1"><span begin="0:01.000" end="0:01.500">Hello</span> <span begin="0:01.500" end="0:02.000">dar</span><span begin="0:02.000" end="0:03.000">kness</span></p>
<p begin="0:03.500" end="0:05.000" ttm:agent="v2"><span begin="0:03.500" end="0:04.000">Hi</span> <span begin="0:04.000" end="0:05.000">there</span><span ttm:role="x-bg"><span begin="0:04.200" end="0:04.800">(ooh)</span></span><span ttm:role="x-translation">skipped</span></p>
</div></body></tt>
"""

guard let lines = TTMLWordParser.parse(ttml) else { fatalError("valid TTML did not parse") }
check(lines.count == 3, "expected 2 lines + 1 background line, got \(lines.count)")

check(lines[0].text == "Hello darkness", "word spacing lost: \(lines[0].text)")
check(lines[0].tokens.map(\.gluedToNext) == [false, true, false],
      "syllable gluing wrong: \(lines[0].tokens.map(\.gluedToNext))")
check(lines[0].startMs == 1000 && lines[0].endMs == 3000, "line timing wrong")
check(lines[0].agent == "v1" && lines[1].agent == "v2", "agents not read")

check(lines[1].text == "Hi there", "second line text: \(lines[1].text)")
check(!lines.contains { $0.text.contains("skipped") }, "translation span leaked into lyrics")

check(lines[2].isBackground && lines[2].text == "(ooh)", "background line missing")
check(lines[2].agent == "v2", "background line lost its singer")

check(TTMLWordParser.parse("not xml at all") == nil, "garbage must not parse")

// One bad character must not cost the rest of the song, nor the character itself.
func song(_ third: String) -> String {
    let rows = ["one", "two", third, "four", "five"].enumerated().map { index, text in
        "<p begin=\"\(index + 1)s\" end=\"\(index + 2)s\"><span begin=\"\(index + 1)s\" end=\"\(index + 2)s\">\(text)</span></p>"
    }
    return "<tt><body><div>\(rows.joined())</div></body></tt>"
}
for (third, expected) in [("you &amp; me", "you & me"), ("you & me", "you & me"), ("you&nbsp;me", "you me"), ("a <3 b", "a <3 b")] {
    let texts = (TTMLWordParser.parse(song(third)) ?? []).map(\.text)
    check(texts == ["one", "two", expected, "four", "five"], "\(third) read as \(texts)")
}

// NetEase yrc: word-timed lines, JSON credit lines skipped, glue by trailing space.
let yrc = """
{"t":0,"c":[{"tx":"作词: "},{"tx":"Someone"}]}
[1000,2000](1000,500,0)Hel(1500,500,0)lo (2000,1000,0)world
[4000,1000](4000,1000,0)再见
"""
let yrcLines = NeteaseYrcParser.parse(yrc)
check(yrcLines.count == 2, "yrc lines: \(yrcLines.count)")
check(yrcLines[0].text == "Hello world", "yrc spacing: \(yrcLines[0].text)")
check(yrcLines[0].tokens.map(\.startMs) == [1000, 1500, 2000], "yrc word starts")
check(yrcLines[0].endMs == 3000, "yrc line end: \(yrcLines[0].endMs)")
check(yrcLines[1].text == "再见", "yrc CJK text")
let backing = NeteaseYrcParser.parse("[0,2000](0,500,0)Hello (500,500,0)(oh (1000,500,0)yeah) (1500,500,0)world")
check(backing.map(\.text) == ["Hello (oh yeah) world"], "yrc words in brackets: \(backing.map(\.text))")
check(backing.first?.tokens.map(\.startMs) == [0, 500, 1000, 1500], "yrc bracket word starts")
check(NeteaseYrcParser.parse("garbage\n[abc,def](x)y").isEmpty, "malformed yrc must yield nothing")

print("TTMLWordParser: all checks passed")
