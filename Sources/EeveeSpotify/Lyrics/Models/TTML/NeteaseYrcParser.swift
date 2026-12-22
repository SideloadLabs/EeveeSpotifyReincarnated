import Foundation

/// Parses NetEase's word-timed `yrc` lyric text
enum NeteaseYrcParser {
    static func parse(_ yrc: String) -> [TTMLWordParser.Line] {
        var lines: [TTMLWordParser.Line] = []

        for rawLine in yrc.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard line.hasPrefix("["), let headerEnd = line.firstIndex(of: "]") else { continue }

            let header = line[line.index(after: line.startIndex)..<headerEnd]
                .split(separator: ",", omittingEmptySubsequences: false)
            guard header.count == 2,
                  let lineStart = Int(header[0]), let lineDuration = Int(header[1]),
                  lineStart >= 0, lineDuration >= 0 else { continue }

            var tokens: [TTMLWordParser.Token] = []
            var rest = line[line.index(after: headerEnd)...]

            while let open = rest.firstIndex(of: "("),
                  let close = rest[open...].firstIndex(of: ")") {
                let numbers = rest[rest.index(after: open)..<close].split(separator: ",")
                let afterMarker = rest[rest.index(after: close)...]
                let wordEnd = afterMarker.firstIndex(of: "(") ?? afterMarker.endIndex
                let word = String(afterMarker[..<wordEnd])
                rest = afterMarker[wordEnd...]

                guard numbers.count >= 2,
                      let start = Int(numbers[0]), let duration = Int(numbers[1]),
                      start >= 0, duration >= 0 else { continue }

                let trimmed = word.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { continue }
                tokens.append(TTMLWordParser.Token(
                    text: trimmed,
                    startMs: start,
                    endMs: start + duration,
                    gluedToNext: !(word.last?.isWhitespace ?? false)
                ))
            }

            guard !tokens.isEmpty else { continue }
            tokens[tokens.count - 1].gluedToNext = false
            lines.append(TTMLWordParser.Line(
                tokens: tokens,
                startMs: lineStart,
                endMs: max(lineStart + lineDuration, tokens.last?.endMs ?? lineStart)
            ))
        }

        return lines
    }
}
