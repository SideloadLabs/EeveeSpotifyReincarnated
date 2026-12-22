import SwiftUI

extension EeveeUISettingsView {
    /// The lyrics color section, back under UI customization: it
    /// lived here originally (shown only for a replacing source),
    /// spent one iteration in the lyrics settings, and returned here
    /// at the user's request (2026-12-09) — this time always shown,
    /// not gated on the lyrics source, since the colors apply to
    /// every lyrics delivery.
    ///
    /// The background is a two-way choice: the original colors, or
    /// the static color picked below (shown while the original
    /// colors are off; with neither, the resolver falls back to a
    /// neutral gray). The player-background normalization and the
    /// separate static-color switch that used to sit here were
    /// removed with the two-way model. The two text colors: left
    /// automatic, LyricsColorResolver derives them readable on the
    /// resolved background; picked colors are kept, with the
    /// resolver still holding them to a readable contrast against
    /// the background. (An earlier iteration also offered the
    /// appearance accent color as a lyrics color source; that was
    /// removed — the accent belongs to the appearance side, where
    /// it now also tints the NPV backdrop.)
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

            // Per-surface backgrounds (2026-12-14): the NPV card
            // and the opened lyrics page each follow the palette
            // background above unless picked separately here. The
            // picks are view-side tints read live, so they apply
            // to the card/page already on screen.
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
