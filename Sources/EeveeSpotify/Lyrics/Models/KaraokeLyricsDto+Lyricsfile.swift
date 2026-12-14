import Foundation

extension KaraokeLyricsDto {
    /// Builds word karaoke from a record's Lyricsfile, aligned to the
    /// synced-LRC lines the DTO carries. The two are separate records
    /// LRCLIB merged into one entry, and measured samples show they
    /// routinely diverge: extra or missing lines on either side
    /// (intros, chorus repeats) and occasional wording variants
    /// ("You're so fuckin' special" vs "So fucking special"). A strict
    /// index-by-index match fired on only 1 of 5 measured word-synced
    /// records, so lines are instead paired sequentially — in order,
    /// by normalized text, skipping lines only one side has — and the
    /// pairing is adopted only when at least half of the LRC lines
    /// found a partner. A pair requires exact normalized-text
    /// equality, so a paired line's words always belong to that line's
    /// text; unpaired LRC lines are pseudo-filled line-style, the way
    /// the other stages fill wordless lines.
    ///
    /// The file's timings also disagree with the LRC's by a fraction
    /// of a second (Creep, line 1: file 19,980ms vs LRC 19,160ms), so
    /// each line's words are re-anchored to the LRC line's start —
    /// the DTO lines are what the native view seeks by, and the
    /// karaoke must agree with them. A word ends where the next word
    /// starts; the last word of a line ends at the line's end, the
    /// same convention the combined source's word-timed stages use.
    static func lyricsfile(
        _ yaml: String,
        timedLines: [(startMs: Int, text: String)]
    ) -> KaraokeLyricsDto? {
        let fileLines = parseLyricsfile(yaml)

        guard !fileLines.isEmpty, fileLines.contains(where: { !$0.words.isEmpty }) else {
            return nil
        }

        // Sequential pairing: timedLine index -> fileLine index.
        var pairs: [Int: Int] = [:]
        var timedIndex = 0
        var fileIndex = 0

        while timedIndex < timedLines.count, fileIndex < fileLines.count {
            let timedText = normalizedLineText(timedLines[timedIndex].text)
            let fileText = normalizedLineText(fileLines[fileIndex].text)

            if timedText == fileText {
                pairs[timedIndex] = fileIndex
                timedIndex += 1
                fileIndex += 1
            } else if timedIndex + 1 < timedLines.count,
                      normalizedLineText(timedLines[timedIndex + 1].text) == fileText {
                // A line only the LRC has (an extra intro, a repeat).
                timedIndex += 1
            } else if fileIndex + 1 < fileLines.count,
                      timedText == normalizedLineText(fileLines[fileIndex + 1].text) {
                // A line only the file has.
                fileIndex += 1
            } else {
                // A wording variant on both sides: leave both
                // unpaired and move on.
                timedIndex += 1
                fileIndex += 1
            }
        }

        guard pairs.count * 2 >= timedLines.count else {
            return nil
        }

        var karaokeLines: [KaraokeLineDto] = []

        for (index, timedLine) in timedLines.enumerated() {
            let lineStartMs = timedLine.startMs
            let lineEndMs = index + 1 < timedLines.count
                ? timedLines[index + 1].startMs
                : lineStartMs + 4000

            if let pairedIndex = pairs[index], !fileLines[pairedIndex].words.isEmpty, !timedLine.text.isEmpty {
                let fileLine = fileLines[pairedIndex]
                let anchorMs = fileLine.words[0].startMs
                let shiftMs = lineStartMs - anchorMs

                var syllables: [KaraokeSyllableDto] = []

                for (wordIndex, word) in fileLine.words.enumerated() {
                    let text = word.text.trimmingCharacters(in: .whitespaces)

                    guard !text.isEmpty else { continue }

                    let wordStartMs = word.startMs + shiftMs
                    let wordEndMs = wordIndex + 1 < fileLine.words.count
                        ? fileLine.words[wordIndex + 1].startMs + shiftMs
                        : lineEndMs

                    syllables.append(KaraokeSyllableDto(
                        text: text,
                        startMs: wordStartMs,
                        endMs: max(wordEndMs, wordStartMs),
                        isPartOfWord: false
                    ))
                }

                if !syllables.isEmpty {
                    karaokeLines.append(KaraokeLineDto(
                        syllables: syllables.markingWordBoundaries(lineText: timedLine.text),
                        startMs: lineStartMs,
                        endMs: lineEndMs
                    ))
                }
            } else if !timedLine.text.isEmpty {
                // Wordless line inside a word-synced track: fill it the
                // way the other stages fill theirs, so publishing word
                // karaoke leaves no hole in the custom lyrics view.
                let pseudoSyllables = timedLine.text
                    .split(whereSeparator: { $0.isWhitespace })
                    .map {
                        KaraokeSyllableDto(
                            text: String($0),
                            startMs: lineStartMs,
                            endMs: lineStartMs,
                            isPartOfWord: false
                        )
                    }

                if !pseudoSyllables.isEmpty {
                    karaokeLines.append(KaraokeLineDto(
                        syllables: pseudoSyllables,
                        startMs: lineStartMs,
                        endMs: lineEndMs
                    ))
                }
            }
        }

        guard !karaokeLines.isEmpty else {
            return nil
        }

        return KaraokeLyricsDto(
            lines: karaokeLines,
            songWriters: [],
            providerCode: nil,
            providerName: "LRCLIB"
        )
    }
}

/// Line text reduced to its comparison form for Lyricsfile
/// alignment: trimmed, lowercased, whitespace runs collapsed.
private func normalizedLineText(_ text: String) -> String {
    text
        .lowercased()
        .split(whereSeparator: { $0.isWhitespace })
        .joined(separator: " ")
}

/// One line of a Lyricsfile, with its word start times.
private struct LyricsfileLine {
    var text: String
    var startMs: Int
    var words: [(text: String, startMs: Int)] = []
}

/// A tolerant line-based parser for the Lyricsfile subset LRCLIB
/// emits — a full YAML parser would be out of place here. Shape:
/// a top-level `lines:` list whose entries start at column 0 with
/// `- text:`, followed by indented `start_ms:`/`end_ms:` and a
/// `words:` list of indented `- text:` entries, each with its own
/// indented `start_ms:`. Words carry no end time. Scalars may be
/// plain, single-quoted (with '' escaping an apostrophe), or
/// double-quoted (backslash escapes).
private func parseLyricsfile(_ yaml: String) -> [LyricsfileLine] {
    var lines: [LyricsfileLine] = []
    var inLinesList = false
    var inWords = false

    for rawLine in yaml.components(separatedBy: "\n") {
        if !inLinesList {
            if rawLine.trimmingCharacters(in: .whitespaces) == "lines:" {
                inLinesList = true
            }
            continue
        }

        if rawLine.hasPrefix("- ") || rawLine.hasPrefix("-") && rawLine.count == 1 {
            // A column-0 dash starts a new lyric line entry.
            let body = rawLine.hasPrefix("- ") ? String(rawLine.dropFirst(2)) : ""

            guard body.hasPrefix("text:") else { continue }

            lines.append(LyricsfileLine(
                text: yamlScalar(String(body.dropFirst("text:".count))),
                startMs: 0
            ))
            inWords = false
            continue
        }

        let trimmed = rawLine.trimmingCharacters(in: .whitespaces)

        if trimmed.hasPrefix("- ") {
            // An indented dash is a word entry of the current line.
            let body = String(trimmed.dropFirst(2))

            guard body.hasPrefix("text:"), !lines.isEmpty else { continue }

            lines[lines.count - 1].words.append((
                text: yamlScalar(String(body.dropFirst("text:".count))),
                startMs: 0
            ))
            continue
        }

        if trimmed == "words:" {
            inWords = true
            continue
        }

        if trimmed.hasPrefix("start_ms:"), !lines.isEmpty {
            let value = Int(trimmed.dropFirst("start_ms:".count)
                .trimmingCharacters(in: .whitespaces)) ?? 0

            if inWords, !lines[lines.count - 1].words.isEmpty {
                lines[lines.count - 1].words[lines[lines.count - 1].words.count - 1].startMs = value
            } else {
                lines[lines.count - 1].startMs = value
            }
        }
    }

    return lines
}

/// Reads one YAML scalar: single-quoted (with '' for an embedded
/// apostrophe), double-quoted (backslash escapes, including the
/// \' form LRCLIB's generator emits), or plain. Whitespace
/// outside the quotes is trimmed; whitespace inside them (a
/// word's trailing space) is preserved.
private func yamlScalar(_ raw: String) -> String {
    let value = raw.trimmingCharacters(in: .whitespaces)

    if value.hasPrefix("'"), value.hasSuffix("'"), value.count >= 2 {
        return String(value.dropFirst().dropLast())
            .replacingOccurrences(of: "''", with: "'")
    }

    if value.hasPrefix("\""), value.hasSuffix("\""), value.count >= 2 {
        var result = ""
        var iterator = value.dropFirst().dropLast().makeIterator()
        var escaped = false

        while let character = iterator.next() {
            if escaped {
                switch character {
                case "n": result.append("\n")
                case "t": result.append("\t")
                default: result.append(character)
                }
                escaped = false
            } else if character == "\\" {
                escaped = true
            } else {
                result.append(character)
            }
        }

        if escaped {
            result.append("\\")
        }

        return result
    }

    return value
}
