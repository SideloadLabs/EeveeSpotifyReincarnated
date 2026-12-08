import Foundation

/// The one place Eevee's lyrics colors are decided. Every delivery
/// path — the replacing source, the official pass-through, the
/// cascade, saved/offline lyrics and the prefetch handoff — resolves
/// through here, so a track looks the same however it was answered.
///
/// The rule that matters most: when Eevee's colors win, the text
/// colors are guaranteed readable on the background they ship with.
/// The pre-resolver code paired any background — including the dark
/// player background of a dark album — with a fixed black line color,
/// which is how the NPV lyrics card ended up dark-on-dark and
/// unreadable. Text colors are now derived from (or checked against)
/// the background's luminance, the way Spotify's own palettes pair a
/// tinted inactive line with a near-extreme active line on their
/// backgrounds.
enum LyricsColorResolver {
    struct Palette: Equatable {
        var background: UInt32
        var line: UInt32
        var activeLine: UInt32
    }

    /// WCAG AA contrast for normal text. Lyrics render large and
    /// bold, so this is stricter than the view strictly needs — it
    /// leaves margin for the Glass NPV card, whose effective
    /// background is the resolved color tinted over the player
    /// backdrop rather than the color itself.
    static let minimumTextContrast = 4.5

    /// `Color.gray` as the old code's `uInt32` conversion produced it.
    static let fallbackBackground: UInt32 = 0xFF7F_7F7F

    /// Decide the delivered colors.
    ///
    /// - `original`: Spotify's own colors for the track, when a
    ///   response provided them. With `displayOriginalColors` on they
    ///   are returned untouched — the long-standing behavior, and the
    ///   pass-through path depends on it.
    /// - `playerBackground`: the raw (not yet normalized) player
    ///   background color, when one is available.
    /// - `accent`: the appearance accent color (see accentARGB), when
    ///   the caller can supply it. The settings can claim it as the
    ///   background (ahead of the static color and the player
    ///   background) and/or as the active line color (ahead of a
    ///   custom pick); as a text color it is held to the same
    ///   contrast floor as any other pick.
    static func resolve(settings: LyricsColorOptions,
                        original: Palette?,
                        playerBackground: UInt32?,
                        accent: UInt32? = nil) -> Palette {
        if settings.displayOriginalColors, let original {
            return original
        }

        let background: UInt32
        if settings.useAccentAsBackground == true, let accent {
            background = accent
        } else if settings.useStaticColor, let parsed = parseHex(settings.staticColor) {
            background = parsed
        } else if let playerBackground {
            background = normalized(playerBackground, factor: Double(settings.normalizationFactor))
        } else {
            background = fallbackBackground
        }

        let derived = derivedTextColors(forBackground: background)
        let line = settings.lineColorOverride.flatMap(parseHex)
            .map { ensuredContrast($0, against: background, minimum: minimumTextContrast) }
            ?? derived.line
        var activeLine = (settings.useAccentAsActiveLine == true ? accent : nil)
            .map { ensuredContrast($0, against: background, minimum: minimumTextContrast) }
            ?? settings.activeLineColorOverride.flatMap(parseHex)
                .map { ensuredContrast($0, against: background, minimum: minimumTextContrast) }
            ?? derived.activeLine
        // The active line must stay distinguishable from the inactive
        // ones even when a custom pick (or its contrast correction)
        // lands on the same value.
        if activeLine == line {
            activeLine = extreme(forBackground: background)
        }

        return Palette(background: background, line: line, activeLine: activeLine)
    }

    /// Spotify-style text colors for a background: the inactive line
    /// is the background blended toward its readable extreme (hue
    /// preserved, as in Spotify's own palettes), the active line is
    /// blended further. Both are then held to the contrast floor.
    static func derivedTextColors(forBackground background: UInt32) -> (line: UInt32, activeLine: UInt32) {
        let target = extreme(forBackground: background)
        let line = ensuredContrast(blend(background, toward: target, amount: 0.55),
                                   against: background, minimum: minimumTextContrast)
        var activeLine = ensuredContrast(blend(background, toward: target, amount: 0.85),
                                         against: background, minimum: minimumTextContrast)
        if activeLine == line { activeLine = target }
        return (line, activeLine)
    }

    /// Move `color` toward black or white — whichever contrasts
    /// better with `background` — just far enough to reach `minimum`
    /// contrast. A color that already qualifies is returned as-is.
    static func ensuredContrast(_ color: UInt32, against background: UInt32, minimum: Double) -> UInt32 {
        if contrastRatio(color, background) >= minimum { return color }
        let target = extreme(forBackground: background)
        // Blending toward the extreme moves the luminance monotonic-
        // ally away from the background's, so the first blend amount
        // that reaches the floor can be binary-searched.
        var low = 0.0, high = 1.0
        for _ in 0..<24 {
            let mid = (low + high) / 2
            if contrastRatio(blend(color, toward: target, amount: mid), background) >= minimum {
                high = mid
            } else {
                low = mid
            }
        }
        return blend(color, toward: target, amount: high)
    }

    /// Pure white or pure black, whichever contrasts more with the
    /// background. One of the two always reaches ≈4.58:1, so the
    /// contrast floor is always attainable.
    static func extreme(forBackground background: UInt32) -> UInt32 {
        contrastRatio(white, background) >= contrastRatio(black, background) ? white : black
    }

    static let white: UInt32 = 0xFFFF_FFFF
    static let black: UInt32 = 0xFF00_0000

    /// The appearance accent as an opaque ARGB value, from the Int
    /// RGB the appearance settings store (`UserDefaults.accentRGB`):
    /// a negative stored value means "no custom accent", which the
    /// appearance side reads as Spotify green — the same fallback
    /// `Theme.accentOrGreen` applies.
    static func accentARGB(storedRGB: Int) -> UInt32 {
        let rgb = storedRGB >= 0 ? storedRGB : 0x1ED760
        return 0xFF00_0000 | UInt32(rgb & 0xFF_FFFF)
    }

    /// The old `Color.normalized` rule, on raw components: brightness
    /// (the weighted 299/587/114 measure the SwiftUI helper used)
    /// below 0.5 mixes toward white, above mixes toward black, by the
    /// distance to the user's factor.
    static func normalized(_ argb: UInt32, factor: Double) -> UInt32 {
        let (r, g, b) = components(argb)
        let brightness = (r * 299 + g * 587 + b * 114) / 1000
        if brightness < 0.5 {
            return blend(argb, toward: white, amount: max(factor - brightness, 0))
        }
        return blend(argb, toward: black, amount: max(brightness - factor, 0))
    }

    /// Parse the hex forms the settings store (the color picker's
    /// `hexString` writes RRGGBB; 3- and 8-digit forms are accepted
    /// like `Color(hex:)` accepted them). Nil for anything else —
    /// notably the empty string an untouched setting holds, which the
    /// old conversion silently turned into a near-transparent black.
    static func parseHex(_ value: String) -> UInt32? {
        let hex = value.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        guard [3, 6, 8].contains(hex.count), let int = UInt64(hex, radix: 16) else { return nil }
        let r, g, b: UInt64
        switch hex.count {
        case 3: (r, g, b) = ((int >> 8) * 17, (int >> 4 & 0xF) * 17, (int & 0xF) * 17)
        case 6: (r, g, b) = (int >> 16, int >> 8 & 0xFF, int & 0xFF)
        default: (r, g, b) = (int >> 16 & 0xFF, int >> 8 & 0xFF, int & 0xFF)
        }
        return 0xFF00_0000 | UInt32(r) << 16 | UInt32(g) << 8 | UInt32(b)
    }

    static func contrastRatio(_ first: UInt32, _ second: UInt32) -> Double {
        let a = relativeLuminance(first), b = relativeLuminance(second)
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }

    static func relativeLuminance(_ argb: UInt32) -> Double {
        let (r, g, b) = components(argb)
        func linear(_ channel: Double) -> Double {
            channel <= 0.04045 ? channel / 12.92 : pow((channel + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b)
    }

    static func blend(_ argb: UInt32, toward target: UInt32, amount: Double) -> UInt32 {
        let (r, g, b) = components(argb)
        let (tr, tg, tb) = components(target)
        let amount = min(max(amount, 0), 1)
        return pack(r: r + (tr - r) * amount, g: g + (tg - g) * amount, b: b + (tb - b) * amount)
    }

    static func components(_ argb: UInt32) -> (r: Double, g: Double, b: Double) {
        (Double((argb >> 16) & 0xFF) / 255, Double((argb >> 8) & 0xFF) / 255, Double(argb & 0xFF) / 255)
    }

    /// Opaque ARGB with the old `uInt32` conversion's truncation, so
    /// resolved colors serialize exactly as the previous code's did.
    static func pack(r: Double, g: Double, b: Double) -> UInt32 {
        0xFF00_0000 | UInt32(min(max(r, 0), 1) * 255) << 16
            | UInt32(min(max(g, 0), 1) * 255) << 8 | UInt32(min(max(b, 0), 1) * 255)
    }
}
