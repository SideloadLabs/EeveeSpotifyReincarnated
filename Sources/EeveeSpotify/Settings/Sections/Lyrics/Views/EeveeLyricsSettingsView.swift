import SwiftUI

struct EeveeLyricsSettingsView: View {
    @StateObject var viewModel = EeveeLyricsSettingsViewModel()
    @State private var karaokeOptions: KaraokeOptions = UserDefaults.karaokeOptions
    @State private var globalTimingMs: Int = UserDefaults.lyricsTimingOffsets.globalMs
    @State private var timingEnabled: Bool = UserDefaults.lyricsTimingEnabled
    @State var spicyLyricsApiKey: String = UserDefaults.spicyLyricsApiKey

    var body: some View {
        List {
            cascadeSection()

            // U2: while the cascade is on, the single-source selection
            // (and the Genius fallback switch) does not apply. The
            // sections stay visible — so what comes back when the
            // cascade is turned off is on screen — but disabled.
            lyricsSourceSection()
                .disabled(viewModel.lyricsCascade.enabled)

            // The lyrics color section lives under UI customization
            // (EeveeUISettingsView), always shown there.

            if viewModel.lyricsSource != .notReplaced || viewModel.lyricsCascade.enabled {
                if viewModel.lyricsSource != .genius {
                    geniusFallbackSection()
                        .disabled(viewModel.lyricsCascade.enabled)
                }

                hideOnErrorSection()
                romanizedLyricsSection()
                lyricsTimingOffsetSection()

                if viewModel.lyricsSource.supportsCustomLyricsView || viewModel.lyricsCascade.enabled {
                    karaokeAppearanceSection()
                    SettingsResetSection(visible: karaokeOptions != KaraokeOptions()) { karaokeOptions = KaraokeOptions() }
                }
            }

            SpacerView()
        }
        .eeveeSettingsStyle()
        .animation(.default, value: viewModel.animationValues)
        .onChange(of: karaokeOptions) { UserDefaults.karaokeOptions = $0 }
        .onChange(of: globalTimingMs) { newValue in
            // Read again: the custom lyrics view may have stored a song's own value since this page opened.
            var offsets = UserDefaults.lyricsTimingOffsets
            offsets.globalMs = newValue
            UserDefaults.lyricsTimingOffsets = offsets
        }
        .onChange(of: timingEnabled) { UserDefaults.lyricsTimingEnabled = $0 }
        .onChange(of: spicyLyricsApiKey) { UserDefaults.spicyLyricsApiKey = $0 }
    }

    @ViewBuilder private func karaokeAppearanceSection() -> some View {
        Section {
            Toggle(
                "karaoke_enabled".localized,
                isOn: $karaokeOptions.enabled
            )

            if karaokeOptions.enabled {
                Picker("karaoke_alignment".localized, selection: $karaokeOptions.textAlignment) {
                    ForEach(KaraokeTextAlignment.allCases, id: \.self) { alignment in
                        Text(alignment.displayName).tag(alignment)
                    }
                }

                Toggle(
                    "karaoke_reversed_direction".localized,
                    isOn: $karaokeOptions.reversedDirection
                )

                Toggle(
                    "karaoke_word_sync_highlight".localized,
                    isOn: $karaokeOptions.wordSyncHighlight
                )

                Toggle(
                    "karaoke_inline_mini_view".localized,
                    isOn: $karaokeOptions.inlineMiniView
                )

                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Text("karaoke_blur_intensity".localized)
                        Spacer()
                        Text(String(format: "%.1f", karaokeOptions.blurIntensity))
                            .foregroundColor(.gray)
                    }
                    Slider(value: $karaokeOptions.blurIntensity, in: 0...4, step: 0.1)
                }
            }
        } header: {
            Text("karaoke_section".localized)
        } footer: {
            Text("karaoke_section_footer".localized)
        }
    }
    
    @ViewBuilder private func geniusFallbackSection() -> some View {
        Section {
            Toggle(
                "genius_fallback".localized,
                isOn: $viewModel.lyricsOptions.geniusFallback
            )
            
            if viewModel.lyricsOptions.geniusFallback {
                Toggle(
                    "show_fallback_reasons".localized,
                    isOn: $viewModel.lyricsOptions.showFallbackReasons
                )
            }
        } footer: {
            Text("genius_fallback_description"
                .localizeWithFormat(viewModel.lyricsSource.description))
        }
    }
    
    @ViewBuilder private func romanizedLyricsSection() -> some View {
        Section {
            Toggle(
                "romanized_lyrics".localized,
                isOn: $viewModel.lyricsOptions.romanization
            )
        } footer: {
            Text("romanized_lyrics_description".localized)
        }
    }
    
    @ViewBuilder private func lyricsTimingOffsetSection() -> some View {
        Section {
            Toggle("lyrics_timing_offset_enabled".localized, isOn: $timingEnabled)

            if timingEnabled {
                Stepper(value: $globalTimingMs, in: -2_000...2_000, step: 100) {
                    HStack {
                        Text("lyrics_timing_offset_global".localized)
                        Spacer()
                        Text(LyricsTimingOffsets.format(globalTimingMs))
                            .foregroundColor(.gray)
                    }
                }
            }
        } header: {
            Text("lyrics_timing_offset_section".localized)
        } footer: {
            Text("lyrics_timing_offset_description".localized)
        }
    }

    @ViewBuilder private func hideOnErrorSection() -> some View {
        Section {
            Toggle(
                "hide_lyrics_on_error".localized,
                isOn: $viewModel.lyricsOptions.hideOnError
            )
        } footer: {
            Text("hide_lyrics_on_error_description".localized)
        }
    }
}
