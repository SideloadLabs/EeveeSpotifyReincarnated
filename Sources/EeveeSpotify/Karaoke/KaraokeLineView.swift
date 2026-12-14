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

    private static func splitUnspacedCJK(_ word: [KaraokeSyllableDto]) -> [[KaraokeSyllableDto]] {
        let text = word.map(\.text).joined()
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
        case .center: return .center
        case .trailing: return .trailing
        }
    }
}

@available(iOS 15.0, *)
struct KaraokeLineView: View {
    let layout: KaraokeLineLayout
    let currentMs: Int
    let isActiveLine: Bool
    let availableWidth: CGFloat
    let alignment: HorizontalAlignment
    /// Distance from the current line, for the Apple Music-style
    /// depth: neighbours stay partly readable, far lines recede.
    var distance: Int = 0

    private var emphasis: (opacity: Double, blurScale: Double, scale: Double) {
        guard UserDefaults.karaokeOptions.lyricsAnimation else {
            return (isActiveLine ? 1.0 : 0.4, isActiveLine ? 0 : 1, isActiveLine ? 1.0 : 0.97)
        }
        if isActiveLine { return (1.0, 0, 1.0) }
        switch distance {
        case 1: return (0.55, 0.55, 0.98)
        case 2: return (0.38, 0.85, 0.97)
        default: return (0.25, 1.0, 0.96)
        }
    }

    var body: some View {
        KaraokeFlowLayout(spacing: 8, alignment: alignment) {
            ForEach(Array(layout.words.enumerated()), id: \.offset) { index, word in
                KaraokeWordView(syllables: word, currentMs: currentMs, isActiveLine: isActiveLine, isRTL: layout.isRTL)
                    .karaokeJoinedToPrevious(layout.joinsPrevious[index])
            }
        }
        .frame(width: availableWidth)
        .opacity(emphasis.opacity)
        .blur(radius: CGFloat(UserDefaults.karaokeOptions.blurIntensity * emphasis.blurScale))
        .scaleEffect(emphasis.scale, anchor: .center)
        .animation(UserDefaults.karaokeOptions.lyricsAnimation
                   ? .spring(response: 0.45, dampingFraction: 0.85)
                   : .easeOut(duration: 0.35), value: isActiveLine)
        .animation(UserDefaults.karaokeOptions.lyricsAnimation
                   ? .easeOut(duration: 0.4) : nil,
                   value: distance)
        // Mirrors word/row order for RTL lines; the fill gradient is flipped separately below.
        .environment(\.layoutDirection, layout.isRTL ? .rightToLeft : .leftToRight)
    }
}

@available(iOS 15.0, *)
private struct KaraokeWordView: View {
    let syllables: [KaraokeSyllableDto]
    let currentMs: Int
    let isActiveLine: Bool
    let isRTL: Bool

    private var wordStartMs: Int { syllables.first?.startMs ?? 0 }
    private var wordEndMs: Int { syllables.last?.endMs ?? wordStartMs }

    private var wordProgress: Double {
        guard isActiveLine, wordEndMs > wordStartMs else {
            return currentMs >= wordEndMs ? 1 : 0
        }
        let raw = Double(currentMs - wordStartMs) / Double(wordEndMs - wordStartMs)
        return min(1, max(0, raw))
    }

    private var scale: Double { KaraokeAnimationCurve.wordScale.value(at: wordProgress) }
    private var glow: Double { KaraokeAnimationCurve.glow.value(at: wordProgress) }
    private var yOffsetFraction: Double { KaraokeAnimationCurve.yOffset.value(at: wordProgress) }

    var body: some View {
        HStack(spacing: 0) {
            ForEach(Array(syllables.enumerated()), id: \.offset) { _, syllable in
                KaraokeSyllableTextView(
                    syllable: syllable,
                    currentMs: currentMs,
                    isActiveLine: isActiveLine,
                    isRTL: isRTL
                )
            }
        }
        .scaleEffect(scale)
        // Curve offsets are em fractions; 28 is the syllable font size.
        .offset(y: CGFloat(yOffsetFraction) * 28)
        .shadow(color: .white.opacity(glow * 0.8), radius: CGFloat(glow * 8))
        .animation(.linear(duration: 1.0 / 30.0), value: wordProgress)
    }
}

@available(iOS 15.0, *)
private struct KaraokeSyllableTextView: View {
    let syllable: KaraokeSyllableDto
    let currentMs: Int
    let isActiveLine: Bool
    let isRTL: Bool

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
        Text(syllable.text)
            .font(.system(size: 28, weight: .bold))
            .foregroundStyle(
                LinearGradient(
                    stops: [
                        .init(color: .white, location: 0),
                        .init(color: .white, location: progress),
                        .init(color: .white.opacity(0.35), location: progress),
                        .init(color: .white.opacity(0.35), location: 1),
                    ],
                    startPoint: gradientStart,
                    endPoint: gradientEnd
                )
            )
            .animation(.linear(duration: 0.08), value: progress)
            .environment(\.layoutDirection, .leftToRight)
    }
}
