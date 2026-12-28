import Foundation

/// Parses the Apple-style TTML that Unison (`richsync`) and the AMLL TTML DB serve
/// lyrics
final class TTMLWordParser: NSObject, XMLParserDelegate {
    struct Token {
        var text: String
        var startMs: Int
        var endMs: Int
        var gluedToNext: Bool
    }

    struct Line {
        var tokens: [Token] = []
        var directText = ""
        var startMs: Int
        var endMs: Int
        var agent: String?
        var isBackground = false

        var text: String {
            if tokens.isEmpty {
                return directText.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            var result = ""
            for (index, token) in tokens.enumerated() {
                result += token.text
                if index + 1 < tokens.count, !token.gluedToNext { result += " " }
            }
            return result
        }
    }

    private struct Span {
        var startMs: Int?
        var endMs: Int?
        var isBackgroundContainer: Bool
        var isIgnored: Bool
        var text = ""
    }

    private(set) var lines: [Line] = []

    private var paragraph: Line?
    private var background: Line?
    private var spans: [Span] = []
    private var ignoredDepth = 0

    static func parse(_ ttml: String) -> [Line]? {
        let original = run(ttml)
        if original.complete, !original.lines.isEmpty { return original.lines }
        let sanitized = ttml
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&(?!(amp|lt|gt|quot|apos|#[0-9]+|#x[0-9a-fA-F]+);)", with: "&amp;", options: .regularExpression)
        let repaired = run(sanitized)
        if repaired.complete, !repaired.lines.isEmpty { return repaired.lines }
        // Still broken: XMLParser stops at the first error, so keep whichever reading got furthest.
        let scanner = TTMLWordParser()
        scanner.scan(sanitized)
        let best = [repaired.lines, original.lines, scanner.lines].max { $0.count < $1.count } ?? []
        return best.isEmpty ? nil : best
    }

    private func scan(_ ttml: String) {
        guard let tag = try? NSRegularExpression(pattern: "<(/?)([A-Za-z_][^\\s/>]*)((?:\"[^\"]*\"|'[^']*'|[^'\">])*?)(/?)>"),
              let attribute = try? NSRegularExpression(pattern: "([A-Za-z_][\\w:.-]*)\\s*=\\s*(?:\"([^\"]*)\"|'([^']*)')") else { return }
        let text = ttml as NSString
        let dummy = XMLParser(data: Data())
        var cursor = 0
        for match in tag.matches(in: ttml, range: NSRange(location: 0, length: text.length)) {
            if match.range.location > cursor {
                let between = text.substring(with: NSRange(location: cursor, length: match.range.location - cursor))
                parser(dummy, foundCharacters: Self.decodingEntities(between))
            }
            cursor = match.range.location + match.range.length
            let name = text.substring(with: match.range(at: 2))
            if match.range(at: 1).length > 0 {
                parser(dummy, didEndElement: name, namespaceURI: nil, qualifiedName: nil)
                continue
            }
            let body = text.substring(with: match.range(at: 3)) as NSString
            var attributes: [String: String] = [:]
            for found in attribute.matches(in: body as String, range: NSRange(location: 0, length: body.length)) {
                let value = found.range(at: 2).location != NSNotFound ? found.range(at: 2) : found.range(at: 3)
                attributes[body.substring(with: found.range(at: 1))] = Self.decodingEntities(body.substring(with: value))
            }
            parser(dummy, didStartElement: name, namespaceURI: nil, qualifiedName: nil, attributes: attributes)
            if match.range(at: 4).length > 0 {
                parser(dummy, didEndElement: name, namespaceURI: nil, qualifiedName: nil)
            }
        }
    }

    private static func decodingEntities(_ value: String) -> String {
        guard value.contains("&") else { return value }
        return value
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&apos;", with: "'")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&amp;", with: "&")
    }

    private static func writeTTMLParseNote(_ error: Error?) {
        NSLog("[EeveeSpotify][TTML] parser stopped: %@", String(describing: error))
    }

    private static func run(_ ttml: String) -> (lines: [Line], complete: Bool) {
        let delegate = TTMLWordParser()
        let parser = XMLParser(data: Data(ttml.utf8))
        parser.delegate = delegate
        let complete = parser.parse()
        if !complete {
            writeTTMLParseNote(parser.parserError)
        }
        return (delegate.lines, complete)
    }

    // MARK: - Time

    /// TTML clock values: `h:mm:ss.fff`, `mm:ss.fff`, `ss.fff`, or an
    /// offset such as `12.5s` / `300ms`. Nil for anything else.
    static func milliseconds(from raw: String?) -> Int? {
        guard var value = raw?.trimmingCharacters(in: .whitespaces), !value.isEmpty else { return nil }
        var scale = 1000.0
        if value.hasSuffix("ms") {
            value.removeLast(2)
            scale = 1
        } else if value.hasSuffix("s") {
            value.removeLast()
        }
        let parts = value.split(separator: ":", omittingEmptySubsequences: false)
        guard (1...3).contains(parts.count) else { return nil }
        var seconds = 0.0
        for part in parts {
            guard let number = Double(part), number.isFinite, number >= 0 else { return nil }
            seconds = seconds * 60 + number
        }
        let result = (parts.count == 1 ? seconds * scale : seconds * 1000).rounded()
        guard result.isFinite, result <= 86_400_000 else { return nil }
        return Int(result)
    }

    private static func localName(_ name: String) -> String {
        name.split(separator: ":").last.map(String.init) ?? name
    }

    // MARK: - XMLParserDelegate

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        switch Self.localName(elementName) {
        case "p":
            paragraph = Line(
                startMs: Self.milliseconds(from: attributeDict["begin"]) ?? 0,
                endMs: Self.milliseconds(from: attributeDict["end"]) ?? 0,
                agent: attributeDict["ttm:agent"] ?? attributeDict["agent"]
            )
            background = nil
            spans = []
            ignoredDepth = 0
        case "span":
            guard paragraph != nil else { return }
            let role = attributeDict["ttm:role"] ?? attributeDict["role"]
            let isBackground = role == "x-bg"
            let isIgnored = role == "x-translation" || role == "x-roman"
            spans.append(Span(
                startMs: Self.milliseconds(from: attributeDict["begin"]),
                endMs: Self.milliseconds(from: attributeDict["end"]),
                isBackgroundContainer: isBackground,
                isIgnored: isIgnored
            ))
            if isIgnored { ignoredDepth += 1 }
            if isBackground, background == nil, let paragraph {
                background = Line(
                    startMs: Self.milliseconds(from: attributeDict["begin"]) ?? paragraph.startMs,
                    endMs: Self.milliseconds(from: attributeDict["end"]) ?? paragraph.endMs,
                    agent: paragraph.agent,
                    isBackground: true
                )
            }
        default:
            break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        guard paragraph != nil, ignoredDepth == 0 else { return }
        guard let top = spans.last else {
            paragraph?.directText += string
            markWordBreakIfWhitespace(string, in: &paragraph)
            return
        }
        if top.isBackgroundContainer {
            markWordBreakIfWhitespace(string, in: &background)
        } else {
            spans[spans.count - 1].text += string
        }
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        switch Self.localName(elementName) {
        case "span":
            guard let span = spans.popLast() else { return }
            if span.isIgnored {
                ignoredDepth = max(0, ignoredDepth - 1)
                return
            }
            guard !span.isBackgroundContainer else { return }
            let trimmed = span.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, let start = span.startMs, let end = span.endMs else { return }
            let insideBackground = spans.contains { $0.isBackgroundContainer }
            let token = Token(
                text: trimmed,
                startMs: start,
                endMs: max(end, start),
                gluedToNext: !(span.text.last?.isWhitespace ?? false)
            )
            if insideBackground {
                background?.tokens.append(token)
            } else {
                paragraph?.tokens.append(token)
            }
        case "p":
            guard var finished = paragraph else { return }
            paragraph = nil
            finalize(&finished)
            if !finished.tokens.isEmpty || !finished.text.isEmpty {
                lines.append(finished)
            }
            if var bg = background {
                finalize(&bg)
                if !bg.tokens.isEmpty { lines.append(bg) }
            }
            background = nil
            spans = []
            ignoredDepth = 0
        default:
            break
        }
    }

    // MARK: - Helpers

    /// Whitespace between two sibling spans ends the word before it.
    private func markWordBreakIfWhitespace(_ string: String, in line: inout Line?) {
        guard string.contains(where: { $0.isWhitespace }),
              let last = line?.tokens.indices.last else { return }
        line?.tokens[last].gluedToNext = false
    }

    private func finalize(_ line: inout Line) {
        if let last = line.tokens.indices.last { line.tokens[last].gluedToNext = false }
        if let first = line.tokens.first, let last = line.tokens.last {
            if line.startMs == 0 || line.startMs > first.startMs { line.startMs = first.startMs }
            line.endMs = max(line.endMs, last.endMs, line.startMs)
        }
    }
}
