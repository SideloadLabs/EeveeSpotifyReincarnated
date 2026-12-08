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
}
