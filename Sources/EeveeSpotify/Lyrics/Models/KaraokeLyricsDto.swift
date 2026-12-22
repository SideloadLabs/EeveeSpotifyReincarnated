import Foundation

/// Codable, like the line and lyrics types below: downloads save them for the offline custom view.
struct KaraokeSyllableDto: Codable {
    var text: String
    var startMs: Int
    var endMs: Int
    var isPartOfWord: Bool
}

extension Array where Element == KaraokeSyllableDto {
    /// Restores word boundaries on timed units whose provider did not
    /// mark them. Several word-sync sources time characters or
    /// syllables but report every unit as a whole word
    /// (`isPartOfWord == false` throughout); the custom view then puts
    /// its inter-word gap between every letter and the line's spaces
    /// disappear into that uniform spacing. The line's own text still
    /// knows where the spaces are, so align the units against it: a
    /// unit is part of a word when the next character of the line is
    /// not whitespace. Units that carry their own surrounding
    /// whitespace (enhanced-LRC / lyricsfile segments such as
    /// `"Shoot "`) encode the boundary directly and are honoured when
    /// no line text is available. Alignment that mostly fails (the
    /// line text is a different script or wording than the units)
    /// leaves the provider's flags untouched.
    func markingWordBoundaries(lineText: String?) -> [KaraokeSyllableDto] {
        let trimmed = map { syllable -> KaraokeSyllableDto in
            var syllable = syllable
            syllable.text = syllable.text.trimmingCharacters(in: .whitespacesAndNewlines)
            return syllable
        }

        if let lineText, !lineText.isEmpty {
            var result = trimmed
            var cursor = lineText.startIndex
            var matched = 0
            for index in result.indices where !result[index].text.isEmpty {
                while cursor < lineText.endIndex, lineText[cursor].isWhitespace {
                    cursor = lineText.index(after: cursor)
                }
                guard cursor < lineText.endIndex else { break }
                let unit = result[index].text
                let range = lineText.range(
                    of: unit,
                    options: [.caseInsensitive, .anchored],
                    range: cursor..<lineText.endIndex
                ) ?? lineText.range(
                    of: unit,
                    options: [.caseInsensitive],
                    range: cursor..<lineText.endIndex
                )
                guard let range else { continue }
                matched += 1
                cursor = range.upperBound
                result[index].isPartOfWord =
                    cursor < lineText.endIndex && !lineText[cursor].isWhitespace
            }
            let usable = trimmed.filter { !$0.text.isEmpty }.count
            if usable > 0, matched * 2 >= usable {
                if let last = result.lastIndex(where: { !$0.text.isEmpty }) {
                    result[last].isPartOfWord = false
                }
                return result
            }
        }

        // No usable line text: fall back to whitespace embedded in
        // the units themselves, when any unit carries it.
        let carriesWhitespace = contains {
            $0.text.first?.isWhitespace == true || $0.text.last?.isWhitespace == true
        }
        guard carriesWhitespace else { return self }
        var result = trimmed
        for index in result.indices {
            let endsWord = self[index].text.last?.isWhitespace == true
                || (index + 1 < count && self[index + 1].text.first?.isWhitespace == true)
            result[index].isPartOfWord = !endsWord
        }
        if let last = result.lastIndex(where: { !$0.text.isEmpty }) {
            result[last].isPartOfWord = false
        }
        return result
    }

    // isPartOfWord glues a syllable to the next one, so spacing and grouping follow the previous flag.
    var plainText: String {
        var text = ""
        var previousIsPartOfWord = false
        for syllable in self {
            if !text.isEmpty && !previousIsPartOfWord {
                text += " "
            }
            text += syllable.text
            previousIsPartOfWord = syllable.isPartOfWord
        }
        return text
    }
}

enum KaraokeTextDirection {
    case leftToRight
    case rightToLeft
}

struct KaraokeLineDto: Codable {
    var syllables: [KaraokeSyllableDto]
    var startMs: Int
    var endMs: Int
    var isOpposite: Bool = false
    var isBackground: Bool = false

    var plainText: String { syllables.plainText }

    var words: [[KaraokeSyllableDto]] {
        var result: [[KaraokeSyllableDto]] = []
        var current: [KaraokeSyllableDto] = []
        for syllable in syllables {
            if current.isEmpty || current.last?.isPartOfWord == true {
                current.append(syllable)
            } else {
                result.append(current)
                current = [syllable]
            }
        }
        if !current.isEmpty { result.append(current) }
        return result
    }

    // Hebrew/Arabic/Syriac/Thaana blocks read RTL, Latin/Cyrillic/Greek LTR; nil for lines with neither ("♪", "(2x)").
    var strongDirection: KaraokeTextDirection? {
        for scalar in plainText.unicodeScalars {
            switch scalar.value {
            case 0x0590...0x05FF,  // Hebrew
                 0x0600...0x06FF,  // Arabic (includes Persian, Urdu, etc.)
                 0x0700...0x074F,  // Syriac
                 0x0750...0x077F,  // Arabic Supplement
                 0x0780...0x07BF,  // Thaana
                 0x0800...0x085F,  // Samaritan & Mandaic
                 0x0870...0x089F,  // Arabic Extended-B
                 0x08A0...0x08FF,  // Arabic Extended-A
                 0xFB1D...0xFB4F,  // Hebrew Presentation Forms
                 0xFB50...0xFDFF,  // Arabic Presentation Forms-A
                 0xFE70...0xFEFF,  // Arabic Presentation Forms-B
                 0x10EC0...0x10EFF: // Arabic Extended-C
                return .rightToLeft
            case 0x0041...0x005A, 0x0061...0x007A,  // Basic Latin
                 0x00C0...0x00D6, 0x00D8...0x00F6, 0x00F8...0x00FF, // Latin-1 Supplement
                 0x0100...0x024F,  // Latin Extended-A & B
                 0x0370...0x03FF,  // Greek
                 0x0400...0x04FF:  // Cyrillic
                return .leftToRight
            default:
                continue
            }
        }
        return nil
    }
}

struct KaraokeLyricsDto: Codable {
    var lines: [KaraokeLineDto]

    var isRTL: Bool {
        var rtl = 0, ltr = 0
        for line in lines {
            switch line.strongDirection {
            case .rightToLeft: rtl += 1
            case .leftToRight: ltr += 1
            case nil: continue
            }
        }
        return rtl > ltr
    }

    var songWriters: [String]
    var providerCode: String?
    var providerName: String? = nil
    var providerUrl: String? = nil
    var uploaderName: String? = nil
    var uploaderUrl: String? = nil
    var makerName: String? = nil
    var makerUrl: String? = nil

    /// Counts for the debug log, so one device session shows which
    /// candidate carried what.
    var metadataSummary: String {
        let syllables = lines.reduce(0) { $0 + $1.syllables.count }
        return "lines=\(lines.count) syllables=\(syllables) "
            + "writers=\(songWriters.count) provider=\(providerCode ?? "none")"
    }
}

extension KaraokeLineDto {
    private enum CodingKeys: String, CodingKey {
        case syllables, startMs, endMs, isOpposite, isBackground
    }

    // Downloads saved before `isOpposite` existed must keep decoding.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        syllables = try container.decode([KaraokeSyllableDto].self, forKey: .syllables)
        startMs = try container.decode(Int.self, forKey: .startMs)
        endMs = try container.decode(Int.self, forKey: .endMs)
        isOpposite = try container.decodeIfPresent(Bool.self, forKey: .isOpposite) ?? false
        isBackground = try container.decodeIfPresent(Bool.self, forKey: .isBackground) ?? false
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(syllables, forKey: .syllables)
        try container.encode(startMs, forKey: .startMs)
        try container.encode(endMs, forKey: .endMs)
        try container.encode(isOpposite, forKey: .isOpposite)
        try container.encode(isBackground, forKey: .isBackground)
    }
}
