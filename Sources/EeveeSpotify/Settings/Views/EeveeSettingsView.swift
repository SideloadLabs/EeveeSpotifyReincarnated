import EeveeSpotifyC
import SwiftUI
import UIKit

struct EeveeSettingsView: View {
    let navigationController: UINavigationController
    
    @State private var hasShownCommonIssuesTip = UserDefaults.hasShownCommonIssuesTip
    @State private var isClearingData = false
    @State private var isPresentingDevNoteSheet = false
    @State private var query = ""

    private func exportDebugLog() {
        guard let data = FileManager.default.contents(atPath: EeveeLog.path), !data.isEmpty else {
            PopUpHelper.showPopUp(message: "no_debug_log_found".localized, buttonText: "no_debug_log_found_ok".localized)
            return
        }
        let share = UIActivityViewController(activityItems: [URL(fileURLWithPath: EeveeLog.path)], applicationActivities: nil)
        if let popover = share.popoverPresentationController, let view = navigationController.view {
            popover.sourceView = view
            popover.sourceRect = CGRect(x: view.bounds.midX, y: view.bounds.midY, width: 0, height: 0)
        }
        WindowHelper.shared.present(share)
    }

    private func clearDebugLog() {
        EeveeLog.clear()
        writeDebugLog("Log cleared by user")
        PopUpHelper.showPopUp(message: "debug_log_cleared".localized, buttonText: "debug_log_cleared_ok".localized)
    }

    // Donations are where the tweak is funded from. It is the only place we ask for money, so the button
    // lives with the other "about" style rows near the bottom of the page rather than up in the feature.
    private static let supportURL = URL(string: "https://sideloadlabs.github.io/donate/")!

    private func openSupportPage() {
        UIApplication.shared.open(Self.supportURL)
    }

    private func wipe(_ work: @escaping () -> Void) {
        isClearingData = true
        DispatchQueue.global(qos: .userInitiated).async {
            work()
            DispatchQueue.main.async { exitApplication() }
        }
    }

    // Pixie's download manager sits with the listening settings. The row only exists when the Pixie
    // companion is loaded; it opens Pixie's own page, so the entry's view is never used.
    private static let pixieDownloadsKey = "manage_downloads"

    // Catalog of individual tweak toggles/buttons, mapped to the top-level
    // settings section that contains them. Used by the search field so the
    // user can find any feature, not just section names.
    private static let searchCatalog: [(String, String)] = [
        ("appearance", "accent_color"),
        ("sponsorblock", "action_auto"),
        ("sponsorblock", "action_disabled"),
        ("sponsorblock", "action_manual"),
        ("sponsorblock", "action_show"),
        ("customization", "active_line_color"),
        ("sponsorblock", "advancedTitle"),
        ("sponsorblock", "allResetSB"),
        ("appearance", "amoled"),
        ("appearance", "appearance_mode"),
        ("appearance", "appearance_pages"),
        ("appearance", "artist"),
        ("appearance", "artist_downloads"),
        ("appearance", "artist_subtitle"),
        ("sponsorblock", "autoSkipSubmissionsTitle"),
        ("appearance", "background_color"),
        ("appearance", "background_color_dark_only_footer"),
        ("appearance", "background_color_section_footer"),
        ("miscellaneous", "block_rating_prompts"),
        ("miscellaneous", "block_rating_prompts_footer"),
        ("miscellaneous", "block_telemetry"),
        ("miscellaneous", "block_telemetry_footer"),
        ("customization", "card_background_color"),
        ("sponsorblock", "categoriesFooter"),
        ("sponsorblock", "categoriesHeader"),
        ("sponsorblock", "categoriesSectionDeps1"),
        ("sponsorblock", "categoriesSectionTitle1"),
        ("sponsorblock", "categoriesTitle"),
        ("sponsorblock", "categoryOneFooter"),
        ("miscellaneous", "clean_share_links"),
        ("miscellaneous", "clean_share_links_description"),
        ("customization", "dark_popups"),
        ("customization", "display_original_colors"),
        ("patching", "do_not_patch_premium"),
        ("lyrics", "do_not_replace_lyrics"),
        ("sponsorblock", "draftsCountSB"),
        ("sponsorblock", "draftsTitle"),
        ("sponsorblock", "enableSponsorblock"),
        ("equalizer", "equalizer"),
        ("equalizer", "equalizer_bands"),
        ("equalizer", "equalizer_clipping_warning_confirm"),
        ("equalizer", "equalizer_clipping_warning_message"),
        ("equalizer", "equalizer_clipping_warning_title"),
        ("equalizer", "equalizer_custom"),
        ("equalizer", "equalizer_headphones"),
        ("equalizer", "equalizer_headphones_footer"),
        ("equalizer", "equalizer_no_correction"),
        ("equalizer", "equalizer_preset"),
        ("equalizer", "equalizer_preset_name"),
        ("equalizer", "equalizer_prevent_clipping"),
        ("equalizer", "equalizer_save_preset"),
        ("equalizer", "equalizer_save_preset_message"),
        ("equalizer", "equalizer_unavailable"),
        ("equalizer", "equalizer_your_presets"),
        ("sponsorblock", "errorNoPodcats"),
        ("sponsorblock", "exclusive_access_category"),
        ("sponsorblock", "filler_category"),
        ("customization", "fullscreen_background_color"),
        ("lyrics", "genius_fallback"),
        ("sponsorblock", "gesturesDeps1"),
        ("sponsorblock", "gesturesDeps2"),
        ("sponsorblock", "gesturesTitle1"),
        ("sponsorblock", "gesturesTitle2"),
        ("appearance", "glass_home"),
        ("appearance", "glass_lyrics_view"),
        ("appearance", "glass_now_playing_bar"),
        ("appearance", "glass_playlist"),
        ("appearance", "glass_search"),
        ("appearance", "glass_spotify"),
        ("appearance", "glass_status_banner"),
        ("appearance", "glass_status_banner_subtitle"),
        ("appearance", "glass_style"),
        ("appearance", "glass_surfaces"),
        ("appearance", "glass_tab_bar"),
        ("sponsorblock", "hiddenSegmentsSB"),
        ("lyrics", "hide_lyrics_on_error"),
        ("lyrics", "hide_lyrics_on_error_description"),
        ("appearance", "home"),
        ("appearance", "home_episode_carousels_footer"),
        ("appearance", "home_gradient_footer"),
        ("appearance", "home_gradient_pages"),
        ("appearance", "home_gradient_style"),
        ("appearance", "home_gradient_strength"),
        ("appearance", "home_gradient_height"),
        ("appearance", "home_gradient_fade"),
        ("appearance", "home_hidden_shelf_add"),
        ("appearance", "home_hidden_shelf_defaults"),
        ("appearance", "home_hidden_shelf_placeholder"),
        ("appearance", "home_hidden_shelf_titles"),
        ("appearance", "home_hidden_shelf_titles_footer"),
        ("appearance", "home_hide"),
        ("appearance", "home_subtitle"),
        ("appearance", "home_unwanted_shelves"),
        ("appearance", "home_unwanted_shelves_footer"),
        ("sponsorblock", "hook_category"),
        ("sponsorblock", "howToUseTitle"),
        ("sponsorblock", "interaction_category"),
        ("sponsorblock", "intro_category"),
        ("lyrics", "karaoke_alignment"),
        ("lyrics", "karaoke_blur_intensity"),
        ("lyrics", "karaoke_enabled"),
        ("lyrics", "karaoke_inline_mini_view"),
        ("lyrics", "karaoke_reversed_direction"),
        ("lyrics", "karaoke_section"),
        ("lyrics", "karaoke_section_footer"),
        ("lyrics", "karaoke_word_sync_highlight"),
        ("customization", "line_color"),
        ("sponsorblock", "linkButtonTitle"),
        ("appearance", "liquid_glass"),
        ("appearance", "liquid_glass_unsupported"),
        ("lyrics", "liriqo_description"),
        ("experiments", "livecontainer_sharing"),
        ("experiments", "livecontainer_sharing_description"),
        ("miscellaneous", "local_playlist_download_button"),
        ("sponsorblock", "localSubmissionsSB"),
        ("sponsorblock", "logOnlyToggle"),
        ("lyrics", "lrclib_api"),
        ("lyrics", "lrcred_description"),
        ("lyrics", "lrcred_link"),
        ("lyrics", "lyrics_additional_info"),
        ("customization", "lyrics_background_color_section"),
        ("customization", "lyrics_background_color_section_description"),
        ("lyrics", "lyrics_cascade_enabled"),
        ("lyrics", "lyrics_cascade_enabled_footer"),
        ("lyrics", "lyrics_cascade_footer"),
        ("lyrics", "lyrics_cascade_prefetch_aggressive"),
        ("lyrics", "lyrics_cascade_prefetch_modest"),
        ("lyrics", "lyrics_cascade_prefetch_off"),
        ("lyrics", "lyrics_cascade_prefetch_preset"),
        ("lyrics", "lyrics_cascade_prefetch_standard"),
        ("lyrics", "lyrics_cascade_section"),
        ("customization", "lyrics_colors_restart_popup"),
        ("lyrics", "lyrics_source"),
        ("lyrics", "lyrics_source_description"),
        ("lyrics", "lyrics_source_restart_popup"),
        ("lyrics", "lyrics_timing_offset_description"),
        ("lyrics", "lyrics_timing_offset_enabled"),
        ("lyrics", "lyrics_timing_offset_global"),
        ("lyrics", "lyrics_timing_offset_section"),
        ("sponsorblock", "managingSegmentsSectionDeps1"),
        ("sponsorblock", "managingSegmentsSectionDeps2"),
        ("sponsorblock", "managingSegmentsSectionTitle1"),
        ("sponsorblock", "managingSegmentsSectionTitle2"),
        ("sponsorblock", "managingSegmentsTitle"),
        ("sponsorblock", "markSegment"),
        ("sponsorblock", "minSegmentDuration"),
        ("appearance", "new_player_design"),
        ("appearance", "new_player_design_footer"),
        ("appearance", "npb_album_tint"),
        ("appearance", "npb_glass_style_footer"),
        ("appearance", "npb_hide_connect"),
        ("appearance", "npb_hide_progress_bar"),
        ("appearance", "npb_round_artwork"),
        ("appearance", "npb_subtitle"),
        ("sponsorblock", "outro_category"),
        ("patching", "overwrite_configuration"),
        ("patching", "overwrite_configuration_description"),
        ("lyrics", "petitlyrics_description"),
        ("lyrics", "unison_description"),
        ("lyrics", "amll_description"),
        ("lyrics", "netease_description"),
        ("lyrics", "lrcmux_description"),
        ("lyrics", "kugou_description"),
        ("appearance", "player"),
        ("appearance", "player_backdrop"),
        ("appearance", "player_backdrop_subtitle"),
        ("appearance", "player_double_tap"),
        ("appearance", "player_gestures"),
        ("appearance", "player_glass_lyrics"),
        ("appearance", "player_haptics"),
        ("appearance", "player_haptics_subtitle"),
        ("appearance", "player_hide_buttons"),
        ("appearance", "player_hide_cards"),
        ("appearance", "player_hide_none"),
        ("appearance", "player_hide_parts"),
        ("appearance", "player_live_motion"),
        ("appearance", "player_live_motion_subtitle"),
        ("appearance", "player_lock_artwork"),
        ("appearance", "player_lock_artwork_subtitle"),
        ("appearance", "player_lock_lift"),
        ("appearance", "player_lock_lift_subtitle"),
        ("appearance", "player_lock_rim"),
        ("appearance", "player_lock_rim_subtitle"),
        ("appearance", "player_progress_thumb"),
        ("appearance", "player_progress_thumb_add"),
        ("appearance", "player_progress_thumb_emoji"),
        ("appearance", "player_progress_thumb_emoji_message"),
        ("appearance", "player_progress_thumb_footer"),
        ("appearance", "player_progress_thumb_off"),
        ("appearance", "player_progress_thumb_own"),
        ("appearance", "player_progress_thumb_own_footer"),
        ("appearance", "player_progress_thumb_own_one"),
        ("appearance", "player_subtitle"),
        ("appearance", "player_zones"),
        ("appearance", "player_zones_three"),
        ("appearance", "player_zones_two"),
        ("sponsorblock", "playerGesturesTitle"),
        ("appearance", "playlist_dividers"),
        ("appearance", "playlist_footer"),
        ("appearance", "playlist_full_cover"),
        ("appearance", "playlist_hide_find"),
        ("appearance", "playlist_pause"),
        ("appearance", "playlist_play"),
        ("appearance", "playlist_subtitle"),
        ("sponsorblock", "preview_category"),
        ("sponsorblock", "regenerateIDSB"),
        ("sponsorblock", "resetButtonTrackLog"),
        ("sponsorblock", "resetTitle"),
        ("sponsorblock", "respectManualSeek"),
        ("lyrics", "romanized_lyrics"),
        ("lyrics", "romanized_lyrics_description"),
        ("appearance", "rounded_artwork"),
        ("sponsorblock", "selfpromo_category"),
        ("sponsorblock", "serverHeader"),
        ("sponsorblock", "settingsResetSB"),
        ("lyrics", "show_fallback_reasons"),
        ("experiments", "show_instagram_destination"),
        ("sponsorblock", "showColoredOverlay"),
        ("sponsorblock", "showToast"),
        ("sponsorblock", "skipBehaviourTitle"),
        ("sponsorblock", "skipToast"),
        ("sponsorblock", "skipToastSectionDeps1"),
        ("sponsorblock", "skipToastSectionDeps2"),
        ("sponsorblock", "skipToastSectionDeps3"),
        ("sponsorblock", "skipToastSectionTitle1"),
        ("sponsorblock", "skipToastSectionTitle2"),
        ("sponsorblock", "skipToastSectionTitle3"),
        ("sponsorblock", "skipToastTitle"),
        ("equalizer", "speed_pitch_reset_hint"),
        ("equalizer", "speed_pitch_type"),
        ("lyrics", "spicylyrics_api_key"),
        ("lyrics", "spicylyrics_api_key_placeholder"),
        ("lyrics", "spicylyrics_description"),
        ("lyrics", "spicylyrics_template_link"),
        ("sponsorblock", "sponsor_category"),
        ("sponsorblock", "sponsorblock_reset_subtitle"),
        ("appearance", "spotify_flags"),
        ("appearance", "state_off"),
        ("customization", "static_color"),
        ("sponsorblock", "submittingSectionDeps1"),
        ("sponsorblock", "submittingSectionDeps2"),
        ("sponsorblock", "submittingSectionTitle1"),
        ("sponsorblock", "submittingSectionTitle2"),
        ("sponsorblock", "submittingTitle"),
        ("appearance", "tab_add"),
        ("appearance", "tab_bar"),
        ("appearance", "tab_bar_clear_glass"),
        ("appearance", "tab_bar_editor_hint"),
        ("appearance", "tab_bar_empty"),
        ("appearance", "tab_bar_hide_labels"),
        ("appearance", "tab_bar_scroll_collapse"),
        ("appearance", "tab_bar_subtitle"),
        ("appearance", "tab_custom"),
        ("appearance", "tab_custom_footer"),
        ("appearance", "tab_custom_title"),
        ("appearance", "tab_custom_uri"),
        ("appearance", "tab_downloads"),
        ("appearance", "tab_invalid_uri"),
        ("appearance", "tab_liked_songs"),
        ("appearance", "tab_podcasts"),
        ("appearance", "tab_queue"),
        ("appearance", "theme"),
        ("appearance", "theme_footer"),
        ("sponsorblock", "toastDuration"),
        ("sponsorblock", "trackLogSubtitle"),
        ("sponsorblock", "trackLogToggle"),
        ("patching", "true_shuffle"),
        ("patching", "true_shuffle_dec"),
        ("sponsorblock", "tuningTitle"),
        ("sponsorblock", "urlText"),
        ("customization", "use_custom_active_line_color"),
        ("customization", "use_custom_card_background"),
        ("customization", "use_custom_fullscreen_background"),
        ("customization", "use_custom_line_color"),
        ("sponsorblock", "votedRecordsSB"),
        ("appearance", "npb_flag_two_lines"),
        ("appearance", "npb_flag_add_button"),
        ("appearance", "npb_flag_queue_badge"),
        ("appearance", "npb_flag_resize"),
        ("appearance", "npb_flag_video"),
        ("appearance", "npb_flag_cover_morph"),
        ("appearance", "npb_flag_transitions"),
        ("appearance", "player_flag_canvas"),
        ("appearance", "player_flag_sheet"),
        ("appearance", "player_flag_header"),
        ("appearance", "player_flag_slider"),
        ("appearance", "player_flag_sticky"),
        ("appearance", "player_flag_queue_sheet"),
        ("appearance", "player_flag_connect_sheet"),
        ("appearance", "player_flag_queue_flip"),
        ("appearance", "player_flag_play_next"),
        ("appearance", "player_hide_count"),
        ("equalizer", "equalizer_clipping"),
        ("equalizer", "equalizer_db"),
        ("equalizer", "equalizer_headroom"),
        ("lyrics", "genius_fallback_description"),
        ("experiments", "show_instagram_destination_description"),
        ("sponsorblock", "creditsTitle"),
        ("sponsorblock", "creditsSubtitle"),
        ("sponsorblock", "markSegmentStartSet"),
        ("spotify_features", "features_search"),
        ("spotify_features", "features_playback"),
        ("spotify_features", "features_trim_silence"),
        ("spotify_features", "features_library"),
        ("spotify_features", "features_recents"),
        ("spotify_features", "features_recents_sort"),
        ("spotify_features", "features_sort_playlists"),
        ("spotify_features", "features_sort_artists"),
        ("spotify_features", "features_denser_rows"),
        ("spotify_features", "features_library_settings"),
        ("spotify_features", "features_library_pro"),
        ("spotify_features", "features_shake_random"),
        ("spotify_features", "features_lockscreen"),
        ("spotify_features", "features_lock_like"),
        ("spotify_features", "features_lock_podcast_skip"),
        ("spotify_features", "features_lock_chapters"),
        ("spotify_features", "features_lock_animated"),
        ("spotify_features", "features_sleep_timer"),
        ("spotify_features", "features_sleep_fade"),
        ("spotify_features", "features_sleep_one_minute"),
        ("spotify_features", "features_home"),
        ("spotify_features", "features_dj_button"),
        ("spotify_features", "features_dj_badge"),
        ("spotify_features", "features_other"),
        ("spotify_features", "features_local_files"),
        ("spotify_features", "features_hide_jam"),
        ("spotify_features", "features_hide_jam_footer"),
    ]

    private static var pixieDownloadsEntries: [SettingsEntry] {
        guard EeveePixieDownloadsAvailable() else { return [] }
        return [SettingsEntry(key: pixieDownloadsKey, icon: "arrow.down.circle.fill", color: .green) { AnyView(EmptyView()) }]
    }

    private static let groups: [SettingsGroup] = [
        SettingsGroup(key: "settings_group_listening", entries: [
            SettingsEntry(key: "patching", icon: "hammer.fill", color: .orange) { AnyView(EeveePatchingSettingsView()) },
            SettingsEntry(key: "lyrics", icon: "quote.bubble.fill", color: .blue) { AnyView(EeveeLyricsSettingsView()) },
            SettingsEntry(key: "sponsorblock", icon: "forward.end.fill", color: .red) { AnyView(SponsorBlockSettingsView()) },
            SettingsEntry(key: "equalizer", icon: "slider.vertical.3", color: Color(hex: "#BF5AF2")) { AnyView(EqualizerSettingsView()) },
        ] + pixieDownloadsEntries),
        SettingsGroup(key: "settings_group_looks", entries: [
            SettingsEntry(key: "appearance", icon: "drop.fill", color: Color(hex: "#30B0C7")) { AnyView(AppearanceSettingsView()) },
            SettingsEntry(key: "customization", icon: "paintpalette.fill", color: Color(hex: "#64D2FF")) { AnyView(EeveeUISettingsView()) },
            SettingsEntry(key: "appIcon", icon: "app.badge.fill", color: .pink) { AnyView(EeveeAppIconPickerView()) },
        ]),
        SettingsGroup(key: "settings_group_advanced", entries: [
            SettingsEntry(key: "spotify_features", icon: "switch.2", color: .green) { AnyView(SpotifyFeaturesView()) },
            SettingsEntry(key: "flags", icon: "flag.fill", color: Color(hex: "#5E5CE6")) { AnyView(FlagBrowserView()) },
            SettingsEntry(key: "experiments", icon: "sparkle", color: .purple) { AnyView(EeveeExperimentsSettingsView()) },
            SettingsEntry(key: "miscellaneous", icon: "ellipsis.circle.fill", color: .gray) { AnyView(EeveeMiscellaneousSettingsView()) },
        ]),
    ]

    init(navigationController: UINavigationController) {
        self.navigationController = navigationController
        SettingsNavigator.navigationController = navigationController
    }

    // Typing suggestions leave a space at the end.
    private var searchText: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var searchResults: [String] {
        let q = searchText
        var sections = [String]()
        var seen = Set<String>()
        func add(_ sectionKey: String) {
            if seen.contains(sectionKey) { return }
            seen.insert(sectionKey)
            sections.append(sectionKey)
        }
        // Section names themselves.
        for group in Self.groups {
            for entry in group.entries {
                let normalized = entry.key.replacingOccurrences(of: "_", with: " ")
                if entry.key.localized.localizedStandardContains(q)
                    || entry.key.localizedStandardContains(q)
                    || normalized.localizedStandardContains(q) {
                    add(entry.key)
                }
            }
        }
        // Individual options: only record which section they live in.
        for (sectionKey, titleKey) in Self.searchCatalog {
            let titleNormalized = titleKey.replacingOccurrences(of: "_", with: " ")
            let sectionNormalized = sectionKey.replacingOccurrences(of: "_", with: " ")
            if titleKey.localized.localizedStandardContains(q)
                || titleNormalized.localizedStandardContains(q)
                || sectionKey.localized.localizedStandardContains(q)
                || sectionNormalized.localizedStandardContains(q) {
                add(sectionKey)
            }
        }
        return sections
    }

    var body: some View {
        List {
            Section {
                SettingsHero()
            }
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets())

            EeveeSettingsVersionView()
            
            if !hasShownCommonIssuesTip {
                CommonIssuesTipView(
                    onDismiss: {
                        hasShownCommonIssuesTip = true
                        UserDefaults.hasShownCommonIssuesTip = true
                    }
                )
            }
            
            Section {
                TextField("settings_search".localized, text: $query)
                    .autocapitalization(.none)
                    .disableAutocorrection(true)
            }

            if searchText.isEmpty {
                ForEach(Self.groups) { group in
                    SettingsGroupSection(group: group) { entry in
                        if entry.key == Self.pixieDownloadsKey, let page = EeveePixieMakeDownloadsController() {
                            navigationController.pushViewController(page, animated: true)
                            return
                        }
                        SettingsNavigator.push(entry.make(), title: entry.key.localized)
                    }
                }
            } else {
                Section(header: Text("settings_search".localized)) {
                    ForEach(searchResults, id: \.self) { sectionKey in
                        let entry = Self.groups.flatMap { $0.entries }.first { $0.key == sectionKey }
                        Button {
                            if sectionKey == Self.pixieDownloadsKey, let page = EeveePixieMakeDownloadsController() {
                                navigationController.pushViewController(page, animated: true)
                                return
                            }
                            if let entry = entry {
                                SettingsNavigator.push(entry.make(), title: sectionKey.localized)
                            }
                        } label: {
                            if let entry = entry {
                                SettingsLabel(title: sectionKey.localized, icon: entry.icon, color: entry.color, chevron: true)
                            } else {
                                Text(sectionKey.localized)
                            }
                        }
                    }
                }
            }

            Section {
                Button {
                    isPresentingDevNoteSheet = true
                } label: {
                    HStack {
                        Image(systemName: "person.fill.questionmark")
                        Text("\("developer_note".localized)...")
                    }
                }
            }
            .sheet(isPresented: $isPresentingDevNoteSheet) {
                EeveeDevNoteView()
            }

            Section {
                Button(action: openSupportPage) {
                    SettingsLabel(
                        title: "support_the_project".localized,
                        subtitle: "support_the_project_description".localized,
                        icon: "cup.and.saucer.fill",
                        color: Color(hex: "#FF5E5B")
                    )
                }
            }

            Section(header: Text("troubleshooting".localized), footer: Text("debug_section_footer".localized)) {
                Toggle(
                    "debug_logging".localized,
                    isOn: Binding<Bool>(
                        get: { UserDefaults.debugLoggingEnabled },
                        set: { UserDefaults.debugLoggingEnabled = $0 }
                    )
                )

                Button(action: exportDebugLog) {
                    SettingsLabel(title: "export_debug_log".localized, icon: "square.and.arrow.up", color: .blue)
                }
                Button(action: clearDebugLog) {
                    SettingsLabel(title: "clear_debug_log".localized, icon: "trash.fill", color: .gray)
                }
            }

            SettingsBackupSection()

            Section(header: Text("reset_section".localized), footer: Text("reset_section_footer".localized)) {
                Button {
                    confirmDestructive(title: "reset_data".localized, message: "reset_data_description".localized, confirm: "reset_data".localized) {
                        wipe { OfflineHelper.resetData(clearCaches: true) }
                    }
                } label: {
                    SettingsLabel(title: "reset_data".localized, subtitle: "reset_data_subtitle".localized, icon: "arrow.counterclockwise", color: .orange)
                }
                Button {
                    confirmDestructive(title: "resetButtonTitle".localized, message: "resetFooter".localized, confirm: "resetButtonTitle".localized) {
                        wipe { FullResetHelper.wipeSpotifyState() }
                    }
                } label: {
                    SettingsLabel(title: "resetButtonTitle".localized, subtitle: "full_reset_subtitle".localized, icon: "exclamationmark.triangle.fill", color: .red)
                }
            }
            .disabled(isClearingData)

            SpacerView()
        }
        .eeveeSettingsStyle()
        
        .animation(.default, value: isClearingData)
        .animation(.default, value: hasShownCommonIssuesTip)
    }
}
