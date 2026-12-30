import SwiftUI

extension Notification.Name {
    static let eeveeKaraokeOptionsChanged = Notification.Name("EeveeKaraokeOptionsChanged")
    /// Same notification the system posts when Low Power Mode changes, without depending on the Swift constant's
    /// spelling across SDK versions.
    static let eeveePowerStateChanged = Notification.Name("NSProcessInfoPowerStateDidChangeNotification")
}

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

enum KaraokeLineAlignment: Equatable {
    case leading
    case center
    case trailing

    var horizontalAlignment: HorizontalAlignment {
        switch self {
        case .leading: return .leading
        case .center: return .center
        case .trailing: return .trailing
        }
    }

    var anchorPoint: UnitPoint {
        switch self {
        case .leading: return .leading
        case .center: return .center
        case .trailing: return .trailing
        }
    }
}

extension KaraokeTextAlignment {
    var lineAlignment: KaraokeLineAlignment {
        switch self {
        case .leading: return .leading
        case .center, .duet: return .center
        case .trailing: return .trailing
        }
    }

    var horizontalAlignment: HorizontalAlignment { lineAlignment.horizontalAlignment }
}

/// Everything about a song's timing that does not depend on the current playback position, worked out once
/// when the lyrics arrive instead of on every frame. The full view and the mini card share it.
@available(iOS 15.0, *)
struct KaraokePlaybackPlan {
    struct Interlude {
        let startMs: Int
        let endMs: Int
        let leadIndex: Int?
        let alignment: KaraokeLineAlignment

        func currentMs(at now: Int) -> Int {
            now >= startMs && now < endMs ? now : (now >= endMs ? endMs : startMs)
        }

        func isActive(at now: Int, activeLineIndex: Int?) -> Bool {
            now >= startMs && now < endMs && activeLineIndex == leadIndex
        }
    }

    struct Line {
        let startMs: Int
        let endMs: Int
        let isBackground: Bool
        let alignment: KaraokeLineAlignment
        let interludeAfter: Interlude?
    }

    let lines: [Line]
    let introInterlude: Interlude?
    /// Indices of the lead (non-backing) lines, in playback order.
    let activeIndices: [Int]
    /// First lead line to show before playback reaches it.
    let firstLeadIndex: Int
    let stackAlignment: KaraokeLineAlignment
    let isRTL: Bool
    let isReversed: Bool

    init(lyrics: KaraokeLyricsDto, options: KaraokeOptions) {
        let source = lyrics.lines
        let songAlignment = options.textAlignment.lineAlignment
        let duet = options.textAlignment == .duet && source.contains { $0.isOpposite }

        // The lead line before each line: backing vocals never become the active line.
        var leadIndices: [Int?] = []
        leadIndices.reserveCapacity(source.count)
        var lastLead: Int?
        for (index, line) in source.enumerated() {
            if !line.isBackground { lastLead = index }
            leadIndices.append(lastLead)
        }

        var built: [Line] = []
        built.reserveCapacity(source.count)
        for (index, line) in source.enumerated() {
            let alignment: KaraokeLineAlignment
            if duet {
                alignment = line.isOpposite ? .trailing : .leading
            } else {
                alignment = songAlignment
            }

            let lead = leadIndices[index]
            var gapStart = line.endMs
            if let lead, lead <= index {
                var maxEnd = Int.min
                for candidate in lead...index {
                    maxEnd = max(maxEnd, source[candidate].endMs)
                }
                if maxEnd != Int.min { gapStart = maxEnd }
            }

            var interlude: Interlude?
            if index + 1 < source.count {
                let nextStart = source[index + 1].startMs
                if nextStart - gapStart >= KaraokeInterludeView.minimumGapMs {
                    interlude = Interlude(
                        startMs: gapStart,
                        endMs: nextStart,
                        // Old behaviour: when every line so far is a backing vocal, fall back to this line's
                        // index so the gap never looks like the intro (where there is no lead index at all).
                        leadIndex: lead ?? index,
                        alignment: songAlignment
                    )
                }
            }

            built.append(Line(
                startMs: line.startMs,
                endMs: line.endMs,
                isBackground: line.isBackground,
                alignment: alignment,
                interludeAfter: interlude
            ))
        }

        self.lines = built
        if let first = source.first, first.startMs >= KaraokeInterludeView.minimumGapMs {
            self.introInterlude = Interlude(startMs: 0, endMs: first.startMs, leadIndex: nil, alignment: songAlignment)
        } else {
            self.introInterlude = nil
        }
        let active = built.indices.filter { !built[$0].isBackground }
        self.activeIndices = active
        self.firstLeadIndex = active.first ?? 0
        self.stackAlignment = songAlignment
        self.isRTL = lyrics.isRTL
        self.isReversed = options.reversedDirection
    }

    func activeLineIndex(at currentMs: Int) -> Int? {
        for index in activeIndices.reversed() where currentMs >= lines[index].startMs {
            return index
        }
        return nil
    }

    /// A backing vocal, or a line that goes on after the next one starts (two singers).
    func isStillSung(_ index: Int, at currentMs: Int) -> Bool {
        guard lines.indices.contains(index) else { return false }
        let line = lines[index]
        return currentMs >= line.startMs && (line.isBackground ? currentMs <= line.endMs : currentMs < line.endMs)
    }

    func lineMs(for index: Int, at currentMs: Int, activeLineIndex: Int?) -> Int {
        guard lines.indices.contains(index) else { return -1 }
        let line = lines[index]
        if line.isBackground {
            if currentMs >= line.startMs && currentMs <= line.endMs { return currentMs }
            return currentMs > line.endMs ? Int.max / 2 : -1
        }
        guard let active = activeLineIndex else { return -1 }
        if index == active || isStillSung(index, at: currentMs) { return currentMs }
        return index < active ? Int.max / 2 : -1
    }
}

/// Colors for the word-sync highlight, resolved from the lyrics color settings so the custom view follows the
/// same picks as the card/page: the sung part takes the custom active-line color.
@available(iOS 15.0, *)
struct KaraokeWordColors: Equatable {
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

/// Settings read once for a lyrics view. Lines receive this instead of reading UserDefaults on every frame.
@available(iOS 15.0, *)
struct KaraokeRenderStyle: Equatable {
    let colors: KaraokeWordColors
    let blurRadius: CGFloat
    let options: KaraokeOptions

    static var current: KaraokeRenderStyle {
        let options = UserDefaults.karaokeOptions
        return KaraokeRenderStyle(
            colors: KaraokeWordColors.current,
            blurRadius: CGFloat(options.blurIntensity),
            options: options
        )
    }
}

@available(iOS 15.0, *)
struct KaraokeLineView: View, Equatable {
    let layout: KaraokeLineLayout
    let currentMs: Int
    let isActiveLine: Bool
    let availableWidth: CGFloat
    let alignment: KaraokeLineAlignment
    let lineVersion: Int
    let colors: KaraokeWordColors
    let blurRadius: CGFloat
    let isBackground: Bool
    let blursInactive: Bool
    let smoothsProgress: Bool

    init(
        layout: KaraokeLineLayout,
        currentMs: Int,
        isActiveLine: Bool,
        availableWidth: CGFloat,
        alignment: KaraokeLineAlignment,
        lineVersion: Int,
        colors: KaraokeWordColors,
        blurRadius: CGFloat,
        isBackground: Bool = false,
        blursInactive: Bool = true,
        smoothsProgress: Bool = true
    ) {
        self.layout = layout
        self.currentMs = currentMs
        self.isActiveLine = isActiveLine
        self.availableWidth = availableWidth
        self.alignment = alignment
        self.lineVersion = lineVersion
        self.colors = colors
        self.blurRadius = blurRadius
        self.isBackground = isBackground
        self.blursInactive = blursInactive
        self.smoothsProgress = smoothsProgress
    }

    /// Skips the body for quiet lines while the ticker only moves the position of the sung line.
    static func == (lhs: KaraokeLineView, rhs: KaraokeLineView) -> Bool {
        lhs.lineVersion == rhs.lineVersion
            && lhs.currentMs == rhs.currentMs
            && lhs.isActiveLine == rhs.isActiveLine
            && lhs.availableWidth == rhs.availableWidth
            && lhs.alignment == rhs.alignment
            && lhs.isBackground == rhs.isBackground
            && lhs.blursInactive == rhs.blursInactive
            && lhs.colors == rhs.colors
            && lhs.blurRadius == rhs.blurRadius
            && lhs.smoothsProgress == rhs.smoothsProgress
    }

    var body: some View {
        KaraokeFlowLayout(spacing: 8, alignment: alignment.horizontalAlignment) {
            ForEach(Array(layout.words.enumerated()), id: \.offset) { index, word in
                KaraokeWordView(
                    syllables: word,
                    currentMs: currentMs,
                    isActiveLine: isActiveLine,
                    isRTL: layout.isRTL,
                    colors: colors,
                    smoothsProgress: smoothsProgress
                )
                .karaokeJoinedToPrevious(layout.joinsPrevious[index])
            }
        }
        .multilineTextAlignment(alignment == .leading ? .leading : (alignment == .trailing ? .trailing : .center))
        .frame(width: availableWidth)
        .opacity(isActiveLine ? 1.0 : (currentMs >= Int.max / 4 ? 0.34 : 0.5))
        .blur(radius: isActiveLine || !blursInactive ? 0 : blurRadius)
        .modifier(KaraokeItalicModifier(isActive: isBackground))
        .scaleEffect(isBackground ? 0.8 : (isActiveLine ? 1.0 : 0.97), anchor: isBackground ? alignment.anchorPoint : .center)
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
    let smoothsProgress: Bool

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
                    colors: colors,
                    smoothsProgress: smoothsProgress
                )
            }
        }
        .scaleEffect(scale)
        // Curve offsets are em fractions; 28 is the syllable font size.
        .offset(y: CGFloat(yOffsetFraction) * 28)
        // No shadow layer at all for words that are not glowing right now.
        .shadow(color: glow > 0.01 ? colors.sung.opacity(glow * 0.8) : .clear, radius: glow > 0.01 ? CGFloat(glow * 8) : 0)
        // Normal mode: smooths the progress between the 30 fps updates like before. Low Power Mode updates direct.
        .animation(smoothsProgress ? .linear(duration: 1.0 / 30.0) : nil, value: wordProgress)
    }
}

@available(iOS 15.0, *)
private struct KaraokeSyllableTextView: View {
    let syllable: KaraokeSyllableDto
    let currentMs: Int
    let isActiveLine: Bool
    let isRTL: Bool
    let colors: KaraokeWordColors
    let smoothsProgress: Bool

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
        // Highlight off: the active line is one uniform color (line sync). On: the gradient boundary sweeps
        // each syllable as it is sung, so the current word reads by color inside the line.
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
            .animation(smoothsProgress ? .linear(duration: 0.08) : nil, value: progress)
            .environment(\.layoutDirection, .leftToRight)
    }
}
