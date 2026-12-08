import SwiftUI

extension EeveeLyricsSettingsView {
    /// The lyrics color section, moved here from the UI settings: it
    /// belongs with the lyrics settings (it decides what every lyrics
    /// delivery looks like), not with general customization, and it
    /// is no longer gated on a replacing source being selected.
    ///
    /// The background controls are the long-standing ones. The two
    /// text colors are new: left automatic, LyricsColorResolver
    /// derives them readable on the resolved background; picked
    /// colors are kept, with the resolver still holding them to a
    /// readable contrast against the background.
    @ViewBuilder func lyricsColorSection() -> some View {
        Section(
            header: Text("lyrics_background_color_section".localized),
            footer: Text("lyrics_background_color_section_description".localized)
        ) {
            Toggle(
                "display_original_colors".localized,
                isOn: $lyricsColors.displayOriginalColors
            )

            // The appearance accent color as the background: it
            // replaces the static/auto background choices below,
            // which hide while it is on (the resolver's precedence —
            // accent, then static, then the player background).
            Toggle(
                "use_accent_as_background".localized,
                isOn: Binding<Bool>(
                    get: { lyricsColors.useAccentAsBackground ?? false },
                    set: { lyricsColors.useAccentAsBackground = $0 }
                )
            )

            if lyricsColors.useAccentAsBackground != true {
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

            // The accent color as the active line color: ahead of a
            // custom pick in the resolver, so the custom controls
            // hide while it is on. The resolver holds the accent to
            // the same readability floor as any other text color.
            Toggle(
                "use_accent_as_active_line".localized,
                isOn: Binding<Bool>(
                    get: { lyricsColors.useAccentAsActiveLine ?? false },
                    set: { lyricsColors.useAccentAsActiveLine = $0 }
                )
            )

            if lyricsColors.useAccentAsActiveLine != true {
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
}
