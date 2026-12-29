import Foundation

/// Parses NetEase's word-timed `yrc` lyric text
enum NeteaseYrcParser {
    /// `(start,duration,0)` before each word. Any other bracket belongs to the lyrics.
    private static let marker = try? NSRegularExpression(pattern: "\\(([0-9]+),([0-9]+)(?:,[^()]*)?\\)")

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
            let body = String(line[line.index(after: headerEnd)...]) as NSString
            let markers = marker?.matches(in: body as String, range: NSRange(location: 0, length: body.length)) ?? []

            for (index, match) in markers.enumerated() {
                let wordStart = match.range.location + match.range.length
                let wordEnd = index + 1 < markers.count ? markers[index + 1].range.location : body.length
                let word = body.substring(with: NSRange(location: wordStart, length: wordEnd - wordStart))

                guard let start = Int(body.substring(with: match.range(at: 1))),
                      let duration = Int(body.substring(with: match.range(at: 2))) else { continue }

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
