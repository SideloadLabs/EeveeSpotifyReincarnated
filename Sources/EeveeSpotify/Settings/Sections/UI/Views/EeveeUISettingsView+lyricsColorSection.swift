import SwiftUI

extension EeveeUISettingsView {
    /// The lyrics color section, back under UI customization: it
    /// lived here originally (shown only for a replacing source),
    /// spent one iteration in the lyrics settings, and returned here
    /// at the user's request (2026-12-09) — this time always shown,
    /// not gated on the lyrics source, since the colors apply to
    /// every lyrics delivery.
    ///
    /// The background controls are the long-standing ones. The two
    /// text colors: left automatic, LyricsColorResolver derives them
    /// readable on the resolved background; picked colors are kept,
    /// with the resolver still holding them to a readable contrast
    /// against the background. (An earlier iteration also offered
    /// the appearance accent color as a lyrics color source; that
    /// was removed — the accent belongs to the appearance side,
    /// where it now also tints the NPV backdrop.)
    @ViewBuilder func lyricsColorSection() -> some View {
        Section(
            header: Text("lyrics_background_color_section".localized),
            footer: Text("lyrics_background_color_section_description".localized)
        ) {
            Toggle(
                "display_original_colors".localized,
                isOn: $lyricsColors.displayOriginalColors
            )

            Toggle(
                "use_static_color".localized,
                isOn: $lyricsColors.useStaticColor
            )

            if lyricsColors.useStaticColor {
                ColorPicker(
                    "static_color".localized,
                    selection: Binding<Color>(
                        get: { Color(hex: lyricsColors.staticColor) },
                        set: { lyricsColors.staticColor = $0.hexString }
                    ),
                    supportsOpacity: false
                )
            }
            else {
                VStack(alignment: .leading, spacing: 5) {
                    Text("color_normalization_factor".localized)

                    Slider(
                        value: $lyricsColors.normalizationFactor,
                        in: 0.2...0.8,
                        step: 0.1
                    )
                }
            }

            Toggle(
                "use_custom_line_color".localized,
                isOn: Binding<Bool>(
                    get: { lyricsColors.useCustomLineColor ?? false },
                    set: { lyricsColors.useCustomLineColor = $0 }
                )
            )

            if lyricsColors.useCustomLineColor == true {
                ColorPicker(
                    "line_color".localized,
                    selection: Binding<Color>(
                        get: { Color(hex: lyricsColors.customLineColor ?? "FFFFFF") },
                        set: { lyricsColors.customLineColor = $0.hexString }
                    ),
                    supportsOpacity: false
                )
            }

            Toggle(
                "use_custom_active_line_color".localized,
                isOn: Binding<Bool>(
                    get: { lyricsColors.useCustomActiveLineColor ?? false },
                    set: { lyricsColors.useCustomActiveLineColor = $0 }
                )
            )

            if lyricsColors.useCustomActiveLineColor == true {
                ColorPicker(
                    "active_line_color".localized,
                    selection: Binding<Color>(
                        get: { Color(hex: lyricsColors.customActiveLineColor ?? "FFFFFF") },
                        set: { lyricsColors.customActiveLineColor = $0.hexString }
                    ),
                    supportsOpacity: false
                )
            }
        }
    }
}
