import Foundation

struct LyricsColorOptions: Codable, Equatable {
    var displayOriginalColors: Bool
    // `useStaticColor` and `normalizationFactor` belonged to the three-way background model (original /
    // static / normalized player background).
    var useStaticColor: Bool
    var staticColor: String
    var normalizationFactor: CGFloat
    // Custom text colors, added after the background-only model shipped.
    var useCustomLineColor: Bool? = nil
    var customLineColor: String? = nil
    var useCustomActiveLineColor: Bool? = nil
    var customActiveLineColor: String? = nil
    // The appearance accent color as a lyrics color source, added with the text colors and removed again
    // (user decision 2026-12-09: the accent belongs to the appearance/NPV side, not to the lyrics colors).
    var useAccentAsBackground: Bool? = nil
    var useAccentAsActiveLine: Bool? = nil
    // Per-surface background overrides (2026-12-14): the NPV lyrics card's background and the opened
    // (fullscreen) lyrics page's background can each be picked separately from the delivered palette's.
    var useCustomCardBackground: Bool? = nil
    var customCardBackground: String? = nil
    var useCustomFullscreenBackground: Bool? = nil
    var customFullscreenBackground: String? = nil

    /// The custom color for inactive lines, when the user picked one.
    var lineColorOverride: String? {
        guard useCustomLineColor == true, let customLineColor, !customLineColor.isEmpty else { return nil }
        return customLineColor
    }

    /// The custom color for the active (sung) line, when the user picked one.
    var activeLineColorOverride: String? {
        guard useCustomActiveLineColor == true, let customActiveLineColor, !customActiveLineColor.isEmpty else { return nil }
        return customActiveLineColor
    }

    /// Whether either text color is user-picked. Text picks apply even while the original background is shown
    /// (2026-12-14): before, `displayOriginalColors` returned Spotify's palette untouched.
    var hasTextColorOverrides: Bool {
        lineColorOverride != nil || activeLineColorOverride != nil
    }

    /// The custom NPV lyrics card background, when picked.
    var cardBackgroundOverride: String? {
        guard useCustomCardBackground == true, let customCardBackground, !customCardBackground.isEmpty else { return nil }
        return customCardBackground
    }

    /// The custom opened-lyrics (fullscreen) background, when picked.
    var fullscreenBackgroundOverride: String? {
        guard useCustomFullscreenBackground == true, let customFullscreenBackground, !customFullscreenBackground.isEmpty else { return nil }
        return customFullscreenBackground
    }
}

extension Notification.Name {
    /// Posted when the lyrics color settings change, so surfaces already on screen (the Glass lyrics card and
    /// page) re-tint immediately instead of keeping the colors they were first laid out with.
    static let eeveeLyricsColorsChanged = Notification.Name("EeveeLyricsColorsChanged")
}
