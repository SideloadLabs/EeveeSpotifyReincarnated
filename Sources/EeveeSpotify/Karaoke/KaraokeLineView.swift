import SwiftUI

struct KaraokeLineLayout {
    let words: [[KaraokeSyllableDto]]
    let joinsPrevious: [Bool]
    let isRTL: Bool

    init(words source: [[KaraokeSyllableDto]], isRTL: Bool) {
        var pieces: [[KaraokeSyllableDto]] = []
        var joins: [Bool] = []

        for word in source {
            let split = Self.splitUnspacedCJK(word)
            for (offset, piece) in split.enumerated() {
                pieces.append(piece)
                joins.append(offset > 0)
            }
        }

        self.words = pieces
        self.joinsPrevious = joins
        self.isRTL = isRTL
    }

    private static func isCJK(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x3040...0x30FF, 0x31F0...0x31FF,   // Hiragana, Katakana
             0x3400...0x4DBF, 0x4E00...0x9FFF,   // CJK ideographs
             0xF900...0xFAFF, 0xFF66...0xFF9F,   // compatibility ideographs, half-width kana
             0xAC00...0xD7AF, 0x1100...0x11FF:   // Hangul
            return true
        default:
            return false
        }
    }

    /// Scripts written without spaces between words whose letters must stay together.
    private static func isUnspacedSoutheastAsian(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x0E00...0x0EFF,   // Thai, Lao
             0x1000...0x109F,   // Myanmar
             0x1780...0x17FF:   // Khmer
            return true
        default:
            return false
        }
    }

    private static func splitUnspacedCJK(_ word: [KaraokeSyllableDto]) -> [[KaraokeSyllableDto]] {
        let text = word.map(\.text).joined()
        // Rows may break between the timed units, never inside one.
        if word.count > 1, text.unicodeScalars.contains(where: isUnspacedSoutheastAsian) {
            return word.map { [$0] }
        }
        guard text.count > 4,
              text.unicodeScalars.contains(where: isCJK),
              !text.contains(where: \.isWhitespace) else { return [word] }

        var pieces: [[KaraokeSyllableDto]] = []
        for syllable in word {
            let characters = Array(syllable.text)
            guard characters.count > 1 else {
                pieces.append([syllable])
                continue
            }
            let span = max(0, syllable.endMs - syllable.startMs)
            for (index, character) in characters.enumerated() {
                pieces.append([KaraokeSyllableDto(
                    text: String(character),
                    startMs: syllable.startMs + span * index / characters.count,
                    endMs: syllable.startMs + span * (index + 1) / characters.count,
                    isPartOfWord: false
                )])
            }
        }
        return pieces
    }
}

extension KaraokeTextAlignment {
    var horizontalAlignment: HorizontalAlignment {
        switch self {
        case .leading: return .leading
        case .center, .duet: return .center
        case .trailing: return .trailing
        }
    }
}

/// Colors for the word-sync highlight, resolved from the lyrics
/// color settings so the custom view follows the same picks as
/// the card/page: the sung part takes the custom active-line
/// color (white when none is picked), the unsung part the custom
/// line color (dimmed white when none is picked).
@available(iOS 15.0, *)
struct KaraokeWordColors {
    let sung: Color
    let unsung: Color
    let highlight: Bool

    static var current: KaraokeWordColors {
        let colors = UserDefaults.lyricsColors
        func color(_ hex: String?) -> Color? {
            guard let hex, let argb = LyricsColorResolver.parseHex(hex) else { return nil }
            return Color(
                red: Double((argb >> 16) & 0xFF) / 255,
                green: Double((argb >> 8) & 0xFF) / 255,
                blue: Double(argb & 0xFF) / 255
            )
        }
        return KaraokeWordColors(
            sung: color(colors.activeLineColorOverride) ?? .white,
            unsung: color(colors.lineColorOverride) ?? Color.white.opacity(0.35),
            highlight: UserDefaults.karaokeOptions.wordSyncHighlight
        )
    }
}

@available(iOS 15.0, *)
struct KaraokeLineView: View {
    let layout: KaraokeLineLayout
    let currentMs: Int
    let isActiveLine: Bool
    let availableWidth: CGFloat
    let alignment: HorizontalAlignment
    var isBackground = false
    var blursInactive = true

    private var anchorPoint: UnitPoint {
        alignment == .leading ? .leading : (alignment == .trailing ? .trailing : .center)
    }

    var body: some View {
        let colors = KaraokeWordColors.current
        KaraokeFlowLayout(spacing: 8, alignment: alignment) {
            ForEach(Array(layout.words.enumerated()), id: \.offset) { index, word in
                KaraokeWordView(syllables: word, currentMs: currentMs, isActiveLine: isActiveLine, isRTL: layout.isRTL, colors: colors)
                    .karaokeJoinedToPrevious(layout.joinsPrevious[index])
            }
        }
        .multilineTextAlignment(alignment == .leading ? .leading : (alignment == .trailing ? .trailing : .center))
        .frame(width: availableWidth)
        .opacity(isActiveLine ? 1.0 : (currentMs >= Int.max / 4 ? 0.34 : 0.5))
        .blur(radius: isActiveLine || !blursInactive ? 0 : CGFloat(UserDefaults.karaokeOptions.blurIntensity))
        .modifier(KaraokeItalicModifier(isActive: isBackground))
        .scaleEffect(isBackground ? 0.8 : (isActiveLine ? 1.0 : 0.97), anchor: isBackground ? anchorPoint : .center)
        .animation(.easeOut(duration: 0.35), value: isActiveLine)
        // Mirrors word/row order for RTL lines; the fill gradient is flipped separately below.
        .environment(\.layoutDirection, layout.isRTL ? .rightToLeft : .leftToRight)
    }
}

@available(iOS 15.0, *)
private struct KaraokeItalicModifier: ViewModifier {
    let isActive: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 16.0, *) {
            content.italic(isActive)
        } else {
            content
        }
    }
}

@available(iOS 15.0, *)
private struct KaraokeWordView: View {
    let syllables: [KaraokeSyllableDto]
    let currentMs: Int
    let isActiveLine: Bool
    let isRTL: Bool
    let colors: KaraokeWordColors

    private var wordStartMs: Int { syllables.first?.startMs ?? 0 }
    private var wordEndMs: Int { syllables.last?.endMs ?? wordStartMs }

    private var wordProgress: Double {
        guard isActiveLine, wordEndMs > wordStartMs else {
            return currentMs >= wordEndMs ? 1 : 0
        }
        let raw = Double(currentMs - wordStartMs) / Double(wordEndMs - wordStartMs)
        return min(1, max(0, raw))
    }

    // Line-sync mode (highlight off) keeps the line uniform: no
    // per-word scale, glow or lift either.
    private var scale: Double { colors.highlight ? KaraokeAnimationCurve.wordScale.value(at: wordProgress) : 1 }
    private var glow: Double { colors.highlight ? KaraokeAnimationCurve.glow.value(at: wordProgress) : 0 }
    private var yOffsetFraction: Double { colors.highlight ? KaraokeAnimationCurve.yOffset.value(at: wordProgress) : 0 }

    var body: some View {
        HStack(spacing: 0) {
            ForEach(Array(syllables.enumerated()), id: \.offset) { _, syllable in
                KaraokeSyllableTextView(
                    syllable: syllable,
                    currentMs: currentMs,
                    isActiveLine: isActiveLine,
                    isRTL: isRTL,
                    colors: colors
                )
            }
        }
        .scaleEffect(scale)
        // Curve offsets are em fractions; 28 is the syllable font size.
        .offset(y: CGFloat(yOffsetFraction) * 28)
        .shadow(color: colors.sung.opacity(glow * 0.8), radius: CGFloat(glow * 8))
        .animation(.linear(duration: 1.0 / 30.0), value: wordProgress)
    }
}

@available(iOS 15.0, *)
private struct KaraokeSyllableTextView: View {
    let syllable: KaraokeSyllableDto
    let currentMs: Int
    let isActiveLine: Bool
    let isRTL: Bool
    let colors: KaraokeWordColors

    // LinearGradient never mirrors .leading/.trailing for RTL, so pick the physical edges here.
    private var gradientStart: UnitPoint { isRTL ? .trailing : .leading }
    private var gradientEnd: UnitPoint { isRTL ? .leading : .trailing }

    private var progress: Double {
        guard isActiveLine, syllable.endMs > syllable.startMs else {
            return currentMs >= syllable.endMs ? 1 : 0
        }
        let raw = Double(currentMs - syllable.startMs) / Double(syllable.endMs - syllable.startMs)
        return min(1, max(0, raw))
    }

    var body: some View {
        // Highlight off: the active line is one uniform color
        // (line sync). On: the gradient boundary sweeps each
        // syllable as it is sung, so the current word reads by
        // color inside the line. Line-only sources give every
        // syllable the line's start with no duration, so progress
        // is 0 or 1 for the whole line and it lights uniformly —
        // the fallback needs no special case.
        let fill = colors.highlight ? progress : (isActiveLine ? 1 : progress)
        Text(syllable.text)
            .font(.system(size: 28, weight: .bold))
            .foregroundStyle(
                LinearGradient(
                    stops: [
                        .init(color: colors.sung, location: 0),
                        .init(color: colors.sung, location: fill),
                        .init(color: colors.unsung, location: fill),
                        .init(color: colors.unsung, location: 1),
                    ],
                    startPoint: gradientStart,
                    endPoint: gradientEnd
                )
            )
            .animation(.linear(duration: 0.08), value: progress)
            .environment(\.layoutDirection, .leftToRight)
    }
}
