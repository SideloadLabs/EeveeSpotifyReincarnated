import SwiftUI

extension EeveeUISettingsView {
    /// The lyrics color section, back under UI customization: it lived here originally (shown only for a
    /// replacing source), spent one iteration in the lyrics settings.
    @ViewBuilder func lyricsColorSection() -> some View {
        Section(
            header: Text("lyrics_background_color_section".localized),
            footer: Text("lyrics_background_color_section_description".localized)
        ) {
            Toggle(
                "display_original_colors".localized,
                isOn: $lyricsColors.displayOriginalColors
            )

            if !lyricsColors.displayOriginalColors {
                ColorPicker(
                    "static_color".localized,
                    selection: Binding<Color>(
                        get: { Color(hex: lyricsColors.staticColor) },
                        set: { lyricsColors.staticColor = $0.hexString }
                    ),
                    supportsOpacity: false
                )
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

            // Per-surface backgrounds (2026-12-14): the NPV card and the opened lyrics page each follow the
            // palette background above unless picked separately here.
            Toggle(
                "use_custom_card_background".localized,
                isOn: Binding<Bool>(
                    get: { lyricsColors.useCustomCardBackground ?? false },
                    set: { lyricsColors.useCustomCardBackground = $0 }
                )
            )

            if lyricsColors.useCustomCardBackground == true {
                ColorPicker(
                    "card_background_color".localized,
                    selection: Binding<Color>(
                        get: { Color(hex: lyricsColors.customCardBackground ?? "FFFFFF") },
                        set: { lyricsColors.customCardBackground = $0.hexString }
                    ),
                    supportsOpacity: false
                )
            }

            Toggle(
                "use_custom_fullscreen_background".localized,
                isOn: Binding<Bool>(
                    get: { lyricsColors.useCustomFullscreenBackground ?? false },
                    set: { lyricsColors.useCustomFullscreenBackground = $0 }
                )
            )

            if lyricsColors.useCustomFullscreenBackground == true {
                ColorPicker(
                    "fullscreen_background_color".localized,
                    selection: Binding<Color>(
                        get: { Color(hex: lyricsColors.customFullscreenBackground ?? "FFFFFF") },
                        set: { lyricsColors.customFullscreenBackground = $0.hexString }
                    ),
                    supportsOpacity: false
                )
            }
        }
    }
}
