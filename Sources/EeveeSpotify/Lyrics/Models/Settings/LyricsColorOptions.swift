import Foundation

struct LyricsColorOptions: Codable, Equatable {
    var displayOriginalColors: Bool
    // `useStaticColor` and `normalizationFactor` belonged to the
    // three-way background model (original / static / normalized
    // player background). The two-way model (2026-12-09) reads only
    // `staticColor`: a stored color applies, an empty one falls back
    // to the resolver's neutral gray. Both fields stay so settings
    // written by older builds keep decoding; nothing reads them.
    var useStaticColor: Bool
    var staticColor: String
    var normalizationFactor: CGFloat
    // Custom text colors, added after the background-only model shipped.
    // Optional throughout: settings written by older builds (and old
    // settings backups) hold only the four fields above and must keep
    // decoding — a missing value means "automatic", exactly what the
    // older builds did (they derived the text colors, just badly).
    var useCustomLineColor: Bool? = nil
    var customLineColor: String? = nil
    var useCustomActiveLineColor: Bool? = nil
    var customActiveLineColor: String? = nil
    // The appearance accent color as a lyrics color source, added
    // with the text colors and removed again (user decision
    // 2026-12-09: the accent belongs to the appearance/NPV side, not
    // to the lyrics colors). The fields stay so settings written by
    // builds that had them keep decoding; nothing reads them.
    var useAccentAsBackground: Bool? = nil
    var useAccentAsActiveLine: Bool? = nil
    // Per-surface background overrides (2026-12-14): the NPV lyrics
    // card's background and the opened (fullscreen) lyrics page's
    // background can each be picked separately from the delivered
    // palette's background and from each other. Optional for the
    // same backward-compatibility reason as the text colors above:
    // a missing value means "follow the palette", exactly what
    // older builds did. These are view-side overrides (the Glass
    // card/page pane tint); the delivered payload's colors — and
    // therefore the text colors resolved against them — are
    // unchanged, so the contrast guarantee still holds against the
    // palette background and the override tints over it at the
    // same alpha the palette tint used.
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

    /// Whether either text color is user-picked. Text picks apply
    /// even while the original background is shown (2026-12-14):
    /// before, `displayOriginalColors` returned Spotify's palette
    /// untouched, so changing a text color with the original
    /// colors on changed nothing at all — the setting looked
    /// broken. Only with no text pick does the original palette
    /// pass through exactly as delivered.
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
    /// Posted when the lyrics color settings change, so surfaces
    /// already on screen (the Glass lyrics card and page) re-tint
    /// immediately instead of keeping the colors they were first
    /// laid out with. The delivered payload's colors are resolved
    /// at delivery time and Spotify caches that payload per track,
    /// so without this the visible card/page kept the old colors
    /// until the track was re-fetched — returning to a track
    /// showed its previous settings.
    static let eeveeLyricsColorsChanged = Notification.Name("EeveeLyricsColorsChanged")
}
