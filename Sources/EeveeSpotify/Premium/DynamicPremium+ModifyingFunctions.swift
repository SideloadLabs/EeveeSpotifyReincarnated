import Foundation
import UIKit

private let liveMessagingAssignmentKeys = Set([
    "ios-campfire-properties-impl.campfire_feature_enabled",
    "ios-feature-sidedrawer-platform.is_list_page_enabled"
])

// "Overwrite configuration" swaps in a bundled snapshot (9.1.76) for the whole resolved configuration.
// Auth/session gates are account- and build-specific, so they stay live: replacing them made 9.2.x
// drop the session on the next launch (logged out after enabling the option and restarting), and offline/download/
// storage settings stay live too, because swapping them made Spotify purge downloaded songs on that restart.
private let liveSessionAssignmentFragments = ["auth", "login", "logout", "session", "oauth", "credential", "offline", "download", "storage", "cache",
                                              "token", "sso", "onboarding", "identity"]

private func isLiveSessionAssignment(scope: String, name: String) -> Bool {
    let key = "\(scope).\(name)".lowercased()
    return liveSessionAssignmentFragments.contains { key.contains($0) }
}

func modifyRemoteConfiguration(_ configuration: inout UcsResponse) {
    modifyAttributes(&configuration.attributes.accountAttributes)

    let overwriteRequested = UserDefaults.overwriteConfiguration
    if ServerSidedFeaturePolicy.shouldOverwriteResolvedConfiguration(
        requested: overwriteRequested
    ) {
        // Messaging availability is assigned to the current account. A bundled
        // Premium snapshot can otherwise hide the chat UI for a different cohort.
        let liveMessagingAssignments = configuration.assignedValues.filter {
            liveMessagingAssignmentKeys.contains("\($0.propertyID.scope).\($0.propertyID.name)")
                || isLiveSessionAssignment(scope: $0.propertyID.scope, name: $0.propertyID.name)
        }

        // If the bundled snapshot can't be resolved, keep Spotify's own
        // configuration instead of crashing mid-modification; the targeted
        // changes in modifyAssignedValues below still apply.
        if let resolvedConfiguration = try? BundleHelper.shared.resolveConfiguration() {
            configuration.resolve.configuration = resolvedConfiguration

            configuration.assignedValues.removeAll {
                liveMessagingAssignmentKeys.contains("\($0.propertyID.scope).\($0.propertyID.name)")
                    || isLiveSessionAssignment(scope: $0.propertyID.scope, name: $0.propertyID.name)
            }
            configuration.assignedValues.append(contentsOf: liveMessagingAssignments)
        } else {
            writeDebugLog("[RemoteConfig] resolveConfiguration failed — skipping configuration overwrite")
        }
    }

    // Apply targeted changes after an optional full overwrite. Doing it
    // before replacement discarded every ad/upsell fix along with Spotify's
    // current feature assignments.
    modifyAssignedValues(&configuration.assignedValues)
}

// Lyrics native block gate (9.2.2, statically determined): every native
// lyrics surface in Now Playing — the scroll provider
// (Lyrics_NPVCommunicatorImpl.LyricsScrollDataProvider) and the lyrics
// card element (Lyrics_CardElementImpl) — is fed by
// Lyrics_RepositoryImpl, whose fetch first runs a metadata check and
// fails with LyricsRepositoryError.metadataCheckFailed when the track's
// server-side metadata says it has no lyrics. That check reads metadata
// Eevee cannot patch (the v4 SPTPlayerTrack has_lyrics injection only
// feeds the fullscreen page's own request), which is why tracks without
// official lyrics got lyrics in the page but never the native block.
// The ios-feature-lyrics property set the repository itself reads —
// its own fields mirror enable_common_capping, is_get_lyrics_v2_enabled,
// lyrics_offline_enabled and enable_v2_extended_metadata_colors from
// the same set — declares enable_has_lyrics_check_bypass for exactly
// this check. Forcing it on lets the repository fetch anyway; Eevee's
// /color-lyrics/v2 substitution then serves the lyrics.
private let lyricsHasLyricsCheckBypass = EeveePropertyReplacement(
    name: "enable_has_lyrics_check_bypass",
    scope: "ios-feature-lyrics",
    modification: .forceBool(true)
)

private let propertyReplacements = [
    lyricsHasLyricsCheckBypass,

    // Append when the account's config omits them, so they work without overwrite-configuration.
    EeveePropertyReplacement(name: "crossfade_enabled", scope: "ios-feature-settings", modification: .forceBool(true)),
    EeveePropertyReplacement(name: "automix_enabled", scope: "ios-feature-settings", modification: .forceBool(true)),

    // ios featue only draws the row, the player core gates the fade on its own scope
    EeveePropertyReplacement(name: "crossfade_enabled", scope: "core-playback-setup", modification: .forceBool(true)),

    EeveePropertyReplacement(name: "use_playback_settings_crossfade", scope: "ios-feature-settings", modification: .forceBool(false)),
    EeveePropertyReplacement(name: "use_playback_settings_gapless", scope: "ios-feature-settings", modification: .forceBool(false)),

    // capping
    EeveePropertyReplacement(name: "enable_common_capping", modification: .remove),
    EeveePropertyReplacement(name: "enable_pns_common_capping", modification: .remove),
    EeveePropertyReplacement(name: "enable_pick_and_shuffle_common_capping", modification: .remove),
    EeveePropertyReplacement(name: "enable_pick_and_shuffle_dynamic_cap", modification: .remove),
    EeveePropertyReplacement(name: "pick_and_shuffle_timecap", modification: .remove),
    EeveePropertyReplacement(scope: "ios-feature-queue", modification: .remove),
    EeveePropertyReplacement(name: "enable_queue_expiration", scope: "core-player", modification: .forceBool(false)),
    
    // also capping idk
    EeveePropertyReplacement(name: "enable_free_on_demand_experiment", modification: .remove),
    EeveePropertyReplacement(name: "enable_free_on_demand_context_menu_experiment", modification: .remove),
    EeveePropertyReplacement(name: "enable_mft_plus_queue", modification: .remove),
    EeveePropertyReplacement(name: "enable_mft_plus_extended_queue", modification: .remove),
    EeveePropertyReplacement(name: "enable_playback_timeout_service", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_playback_timeout_error_ui", modification: .setBool(false)),
    EeveePropertyReplacement(name: "playback_timeout_action", modification: .setEnum("Nothing")),
    EeveePropertyReplacement(name: "is_remove_from_queue_enabled_for_mft_plus", modification: .remove),
    EeveePropertyReplacement(name: "is_reordering_for_mft_plus_allowed", modification: .remove),
    
    // Ads & Campaigns
    EeveePropertyReplacement(name: "ads", modification: .setBool(false)),
    EeveePropertyReplacement(name: "ad_metadata", modification: .remove),
    EeveePropertyReplacement(name: "ad_slots", modification: .remove),
    EeveePropertyReplacement(name: "enable_ads", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_audio_ads", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_display_ads", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_video_ads", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_premium_upsell", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_upsell", modification: .setBool(false)),
    EeveePropertyReplacement(name: "show_upsell", modification: .setBool(false)),
    EeveePropertyReplacement(name: "show_premium_upsell", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_campaigns", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_promotions", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_search_ad", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_search_ads", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_search_banner_ad", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_search_banner_ads", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_search_sponsored_ad", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_search_sponsored_ads", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_search_upsell", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_home_ad", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_home_ads", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_home_banner_ad", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_home_banner_ads", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_home_sponsored_ad", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_home_sponsored_ads", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_home_upsell", modification: .setBool(false)),

    // Spotify 9.1.66+ moved the most visible free-tier prompts into dedicated
    // Swift services. Seed these scoped values even when the account's UCS
    // response omits them; setBool-only replacements cannot do that.
    EeveePropertyReplacement(name: "is_enabled_pt2", scope: "ios-feature-shuffletoggleupsell", modification: .forceBool(false)),
    EeveePropertyReplacement(name: "linear_upsell_new_style_experiment_enabled", scope: "ios-feature-shuffletoggleupsell", modification: .forceBool(false)),
    EeveePropertyReplacement(name: "play_modes_upsell_new_style_experiment_enabled", scope: "ios-feature-shuffletoggleupsell", modification: .forceBool(false)),
    EeveePropertyReplacement(name: "free_user_shuffle_upsell_sheet_enabled", scope: "ios-jam-freeusershuffleupsellsheetpage-impl", modification: .forceBool(false)),
    EeveePropertyReplacement(name: "free_user_skip_upsell_sheet_enabled", scope: "ios-jam-freeuserskipupsellpage-impl", modification: .forceBool(false)),
    EeveePropertyReplacement(name: "free_hosted_jams_upsell_enabled", scope: "ios-jam-freehostedjamsupsell-impl", modification: .forceBool(false)),
    EeveePropertyReplacement(
        name: ServerSidedFeaturePolicy.premiumGatedJamEntryPoint.name,
        scope: ServerSidedFeaturePolicy.premiumGatedJamEntryPoint.scope,
        modification: .forceBool(false)
    ),
    EeveePropertyReplacement(name: "is_promo_cta_enabled", scope: "ios-reinventfree-contextualupsellpremiumpromo-impl", modification: .forceBool(false)),
    EeveePropertyReplacement(name: "show_time_cap_upsell_with_premium_badge", scope: "ios-reinventfree-contextualupsellpremiumpromo-impl", modification: .forceBool(false)),
    EeveePropertyReplacement(name: "enable_video_time_cap_upsell", scope: "ios-reinventfree-controllerui-impl", modification: .forceBool(false)),
    EeveePropertyReplacement(name: "enable_video_time_cap_upsell_on_search", scope: "ios-reinventfree-controllerui-impl", modification: .forceBool(false)),
    EeveePropertyReplacement(name: "music_video_upsell_enabled", scope: "ios-reinventfree-timecappivot-impl", modification: .forceBool(false)),
    EeveePropertyReplacement(name: "is_gbb_upsell_enabled", scope: "ios-settings-mediaqualitypageplugin-impl", modification: .forceBool(false)),
    EeveePropertyReplacement(name: "should_show_pigeon_upsell", scope: "ios-settings-mediaqualitypageplugin-impl", modification: .forceBool(false)),
    EeveePropertyReplacement(name: "preview_ended_upsell_enabled", scope: "ios-system-listeningparties", modification: .forceBool(false)),
    EeveePropertyReplacement(name: "enable_now_playing_ad", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_now_playing_ads", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_now_playing_banner_ad", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_now_playing_banner_ads", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_now_playing_sponsored_ad", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_now_playing_sponsored_ads", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_now_playing_upsell", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_artist_ad", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_artist_ads", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_artist_banner_ad", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_artist_banner_ads", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_artist_sponsored_ad", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_artist_sponsored_ads", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_artist_upsell", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_playlist_ad", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_playlist_ads", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_playlist_banner_ad", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_playlist_banner_ads", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_playlist_sponsored_ad", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_playlist_sponsored_ads", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_playlist_upsell", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_album_ad", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_album_ads", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_album_banner_ad", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_album_banner_ads", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_album_sponsored_ad", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_album_sponsored_ads", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_album_upsell", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_library_ad", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_library_ads", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_library_banner_ad", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_library_banner_ads", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_library_sponsored_ad", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_library_sponsored_ads", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_library_upsell", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_audiobook_ad", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_audiobook_ads", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_audiobook_banner_ad", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_audiobook_banner_ads", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_audiobook_sponsored_ad", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_audiobook_sponsored_ads", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_audiobook_upsell", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_podcast_ad", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_podcast_ads", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_podcast_banner_ad", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_podcast_banner_ads", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_podcast_sponsored_ad", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_podcast_sponsored_ads", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_podcast_upsell", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_sponsored_content", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_sponsored_playlists", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_sponsored_sessions", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_sponsored_stories", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_sponsored_videos", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_sponsored_artist", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_sponsored_artists", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_sponsored_album", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_sponsored_albums", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_sponsored_track", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_sponsored_tracks", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_sponsored_show", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_sponsored_shows", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_sponsored_episode", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_sponsored_episodes", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_sponsored_audiobook", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_sponsored_audiobooks", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_sponsored_podcast", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_sponsored_podcasts", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_sponsored_search", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_sponsored_search_results", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_sponsored_search_banner", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_sponsored_search_banners", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_sponsored_home", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_sponsored_home_banner", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_sponsored_home_banners", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_sponsored_now_playing", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_sponsored_now_playing_banner", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_sponsored_now_playing_banners", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_sponsored_artist_banner", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_sponsored_artist_banners", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_sponsored_playlist_banner", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_sponsored_playlist_banners", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_sponsored_album_banner", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_sponsored_album_banners", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_sponsored_library_banner", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_sponsored_library_banners", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_sponsored_audiobook_banner", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_sponsored_audiobook_banners", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_sponsored_podcast_banner", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_sponsored_podcast_banners", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_sponsored_search_sponsored_ad", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_sponsored_search_sponsored_ads", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_sponsored_home_sponsored_ad", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_sponsored_home_sponsored_ads", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_sponsored_now_playing_sponsored_ad", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_sponsored_now_playing_sponsored_ads", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_sponsored_artist_sponsored_ad", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_sponsored_artist_sponsored_ads", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_sponsored_playlist_sponsored_ad", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_sponsored_playlist_sponsored_ads", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_sponsored_album_sponsored_ad", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_sponsored_album_sponsored_ads", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_sponsored_library_sponsored_ad", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_sponsored_library_sponsored_ads", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_sponsored_audiobook_sponsored_ad", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_sponsored_audiobook_sponsored_ads", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_sponsored_podcast_sponsored_ad", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_sponsored_podcast_sponsored_ads", modification: .setBool(false)),
    
    // ─────────────────────────────────────────────────────────────────────
    // Ad on App Open — the "Advertisement" home-screen banner (Pepsi, etc.)
    // ─────────────────────────────────────────────────────────────────────
    EeveePropertyReplacement(scope: "ios-ad-on-app-open", modification: .remove),
    // The modern RemoteConfig scope for AdOnAppOpen (confirmed in binary).
    // This is the scope that the AuthFetcher re-fetches after minimumFetchIntervalSeconds
    // (typically a few hours), causing ads to reappear. Removing this scope prevents
    // the AdOnAppOpenServiceImpl from enabling the ad on subsequent re-fetches.
    EeveePropertyReplacement(scope: "ios-feature-adonappopen", modification: .remove),
    // Explicitly disable the individual flags within ios-feature-adonappopen scope
    // to ensure they are disabled even if the scope removal is not effective.
    EeveePropertyReplacement(name: "enabled", scope: "ios-feature-adonappopen", modification: .setBool(false)),
    EeveePropertyReplacement(name: "background_refresh_frequency_seconds", scope: "ios-feature-adonappopen", modification: .setBool(false)),
    EeveePropertyReplacement(name: "is_ad_on_app_open_enabled", modification: .setBool(false)),
    EeveePropertyReplacement(name: "ad_on_app_open_enabled", modification: .setBool(false)),
    EeveePropertyReplacement(name: "adonappopen_enabled", modification: .setBool(false)),

    // ─────────────────────────────────────────────────────────────────────
    // Marquee — full-screen artist/brand ad overlay
    // ─────────────────────────────────────────────────────────────────────
    EeveePropertyReplacement(scope: "marquee", modification: .remove),
    // Modern RemoteConfig scope for Marquee (confirmed in binary as 'ios-feature-marquee').
    EeveePropertyReplacement(scope: "ios-feature-marquee", modification: .remove),

    // ─────────────────────────────────────────────────────────────────────
    // Leave Behind ads — shown when leaving Now Playing
    // ─────────────────────────────────────────────────────────────────────
    EeveePropertyReplacement(scope: "leavebehindadsbase", modification: .remove),
    // Modern RemoteConfig scope for Leave Behind ads (confirmed in binary as 'ios-feature-leavebehindadsbase').
    EeveePropertyReplacement(scope: "ios-feature-leavebehindadsbase", modification: .remove),

    // Unified leave-behind cards are delivered into the Now Playing scroll
    // independently of the older EmbeddedNPV switches. These are the flags
    // used by Spotify 9.1.76 for the ad shown in issue #104.
    EeveePropertyReplacement(name: "unified_leavebehind_npv_scroll_music_enabled", scope: "ios-nowplaying-scroll-impl", modification: .forceBool(false)),
    EeveePropertyReplacement(name: "unified_leavebehind_npv_scroll_podcast_enabled", scope: "ios-nowplaying-scroll-impl", modification: .forceBool(false)),
    EeveePropertyReplacement(name: "use_unified_leavebehind_fetch", scope: "ios-feature-embeddedplaylist", modification: .forceBool(false)),

    // Keep the older EmbeddedNPV renderer dormant as a second line of defence.
    EeveePropertyReplacement(name: "foreground_enabled", scope: "ios-adsnowplaying-embeddednpv-impl", modification: .forceBool(false)),
    EeveePropertyReplacement(name: "music_track_change_enabled", scope: "ios-adsnowplaying-embeddednpv-impl", modification: .forceBool(false)),
    EeveePropertyReplacement(name: "enable_ads_on_podcast", scope: "ios-adsnowplaying-embeddednpv-impl", modification: .forceBool(false)),

    // ─────────────────────────────────────────────────────────────────────
    // In-stream / audio / video stream ads
    // ─────────────────────────────────────────────────────────────────────
    EeveePropertyReplacement(scope: "ios-feature-instreamads", modification: .remove),

    // ─────────────────────────────────────────────────────────────────────
    // Embedded ad CTA elements — search-page and home-page display ads
    // These scopes are responsible for the 'Advertisement' banners shown
    // in the screenshots (Cartier on Search, Ross on Home).
    // Confirmed scope names from binary analysis of the decrypted IPA.
    // ─────────────────────────────────────────────────────────────────────
    EeveePropertyReplacement(scope: "ios-adsembedded-embeddedctaelements-impl", modification: .remove),
    EeveePropertyReplacement(scope: "ios-adsnowplaying-embeddednpv-impl", modification: .remove),
    EeveePropertyReplacement(scope: "ios-adsplatform-elementimpl", modification: .remove),
    EeveePropertyReplacement(scope: "ios-system-adssponsoredcontext", modification: .remove),

    // ─────────────────────────────────────────────────────────────────────
    // Ads base infrastructure
    // ─────────────────────────────────────────────────────────────────────
    EeveePropertyReplacement(name: "enable_ads_connect_state_observer", scope: "ios-feature-adsbase", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_minimal_preroll_management", scope: "ios-feature-adsbase", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_swift_ads_base_movement_logger", scope: "ios-feature-adsbase", modification: .setBool(false)),

    // ─────────────────────────────────────────────────────────────────────
    // Ads Swift context tracking
    // ─────────────────────────────────────────────────────────────────────
    EeveePropertyReplacement(scope: "ios-feature-adsswift", modification: .remove),

    // ─────────────────────────────────────────────────────────────────────
    // Now Playing video ads
    // ─────────────────────────────────────────────────────────────────────
    EeveePropertyReplacement(name: "embedded_npv_video_show_with_canvas", scope: "ios-feature-adsnowplayingui", modification: .forceBool(false)),

    // ─────────────────────────────────────────────────────────────────────
    // Sponsored context (sponsored playlists in Now Playing bar)
    // ─────────────────────────────────────────────────────────────────────
    EeveePropertyReplacement(name: "sponsored_context_mismatch_aderror_enabled", scope: "ios-feature-adssponsoredcontext", modification: .setBool(false)),
    EeveePropertyReplacement(name: "sponsored_playlist_v2_enabled", scope: "ios-feature-adssponsoredcontext", modification: .setBool(false)),
    EeveePropertyReplacement(name: "sponsored_npb_slot_fetch_enabled", scope: "ios-feature-adssponsoredcontextnpbattachment", modification: .setBool(false)),

    // ─────────────────────────────────────────────────────────────────────
    // Ads identity tracking (SKAdNetwork / attribution)
    // ─────────────────────────────────────────────────────────────────────
    EeveePropertyReplacement(scope: "ios-feature-adsidentitytracking", modification: .remove),

    // ─────────────────────────────────────────────────────────────────────
    // Search page ads & promotions
    // ─────────────────────────────────────────────────────────────────────
    EeveePropertyReplacement(name: "prompted_playlist_merchandizing_enabled", scope: "ios-feature-search", modification: .setBool(false)),
    EeveePropertyReplacement(name: "social_proof_playlist_enabled", scope: "ios-feature-search", modification: .setBool(false)),
    EeveePropertyReplacement(name: "social_proof_plays_in_search_enabled", scope: "ios-feature-search", modification: .setBool(false)),
    EeveePropertyReplacement(name: "video_carousel_section_enabled", scope: "ios-feature-search", modification: .setBool(false)),
    EeveePropertyReplacement(name: "watch_feed_section_enabled", scope: "ios-feature-search", modification: .setBool(false)),

    // ─────────────────────────────────────────────────────────────────────
    // Additional legacy / non-scoped ad flags
    // ─────────────────────────────────────────────────────────────────────
    EeveePropertyReplacement(name: "enable_popups", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_leave_behind_ads_card_element", modification: .setBool(false)),
    EeveePropertyReplacement(name: "music_npv_leavebehinds_enabled", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_ads_on_podcast", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_display_element", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_video_element", modification: .setBool(false)),
    EeveePropertyReplacement(name: "is_promo_cta_enabled", modification: .setBool(false)),
    EeveePropertyReplacement(name: "show_time_cap_upsell_with_premium_badge", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_video_time_cap_upsell", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_video_time_cap_upsell_on_search", modification: .setBool(false)),
    EeveePropertyReplacement(name: "music_video_upsell_enabled", modification: .setBool(false)),
    EeveePropertyReplacement(name: "is_gbb_upsell_enabled", modification: .setBool(false)),
    EeveePropertyReplacement(name: "should_show_pigeon_upsell", modification: .setBool(false)),
    EeveePropertyReplacement(name: "disable_suggested_tracks_upsell", modification: .setBool(true)),
    EeveePropertyReplacement(name: "is_enabled_pt2", modification: .setBool(false)),
    EeveePropertyReplacement(name: "show_skip_button_during_skippable_ads", modification: .setBool(true)),
    EeveePropertyReplacement(name: "sponsored_playlist_v2_header_dismissible", modification: .setBool(true)),
    EeveePropertyReplacement(name: "use_mock_sponsorship_endpoint", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_popup", modification: .setBool(false)),
    EeveePropertyReplacement(name: "show_popups", modification: .setBool(false)),
    EeveePropertyReplacement(name: "show_popup", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_interstitials", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_interstitial", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_overlays", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_overlay", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_promotions_on_home", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_promotions_on_search", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_search_page_ads", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_home_page_ads", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_billboard", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_billboards", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_audio_ads_player", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_display_ads_player", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_video_ads_player", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_audio_ads_player_v2", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_display_ads_player_v2", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_video_ads_player_v2", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_sponsored_search_results_v2", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_sponsored_home_results_v2", modification: .setBool(false)),

    // 😡😡😡 spotify, stop changing the scroll logic
    EeveePropertyReplacement(name: "should_nova_scroll_use_scrollsita", modification: .remove),

    // ─────────────────────────────────────────────────────────────────────
    // Lyrics share button — Spotify gates this behind a remote-config flag
    // that is only enabled for premium accounts. Force it on so the share
    // button works even when overwrite-configuration is disabled.
    // ─────────────────────────────────────────────────────────────────────
    EeveePropertyReplacement(name: "enable_lyrics_share", scope: "ios-feature-lyrics", modification: .forceBool(true)),
    EeveePropertyReplacement(name: "lyrics_share_enabled", scope: "ios-feature-lyrics", modification: .forceBool(true)),
    EeveePropertyReplacement(name: "enable_lyrics_sharing", scope: "ios-feature-lyrics", modification: .forceBool(true)),
    EeveePropertyReplacement(name: "is_lyrics_share_enabled", scope: "ios-feature-lyrics", modification: .forceBool(true)),
    EeveePropertyReplacement(name: "lyrics_shareable", scope: "ios-feature-lyrics", modification: .forceBool(true)),
    EeveePropertyReplacement(name: "enable_share_link_preview_uploads", scope:"ios-feature-lyrics", 
    modification: .forceBool(true)),
    EeveePropertyReplacement(name: "enable_sharing_v2", scope: "ios-feature-lyrics", 
    modification: .forceBool(true)),
    // Also patch without scope in case flag is top-level / un-scoped
    EeveePropertyReplacement(name: "enable_lyrics_share", modification: .forceBool(true)),
    EeveePropertyReplacement(name: "lyrics_share_enabled", modification: .forceBool(true)),
    EeveePropertyReplacement(name: "enable_lyrics_sharing", modification: .forceBool(true)),
    EeveePropertyReplacement(name: "is_lyrics_share_enabled", modification: .forceBool(true)),
    EeveePropertyReplacement(name: "lyrics_shareable", modification: .forceBool(true)),
    EeveePropertyReplacement(name: "enable_share_link_preview_uploads", modification: .forceBool(true)),
    EeveePropertyReplacement(name: "enable_sharing_v2", modification: .forceBool(true))
]

// With Pixie: turn the core's offline playable cache (Offline Backup) on. Cached keys are usable offline only while
// it is on; whether it is used is Spotify's own Offline access switch. offline_playable_cache_allow_default stays
// the server's: with it on, the core switches Offline access on by itself, marked automatic; the server refused
// that device token (7028) and the core then removed every download.
let offlineBackupReplacements = [
    EeveePropertyReplacement(name: "offline_playable_cache", scope: "core-offline", modification: .forceBool(true)),
]

private func modifyAssignedValues(_ values: inout [AssignedValue]) {
    applyPropertyReplacements(propertyReplacements, to: &values)
    if pixieCompanionPresent { applyPropertyReplacements(offlineBackupReplacements, to: &values) }

    for index in values.indices {
        let scope = values[index].propertyID.scope.lowercased()
        let name = values[index].propertyID.name.lowercased()
        guard case .boolValue(let b) = values[index].structuredValue, b.value else { continue }
        if isCohortAdOrUpsellFlag(scope: scope, name: name) {
            values[index].boolValue = BoolValue.with { $0.value = false }
            writeDebugLog("[ORACLE][COHORT_FLAG_KILLED] \(scope).\(name)")
        }
    }
}

// The subset of propertyReplacements vetted for 9.2's remote-config v3 path.
// A declaration is included only when every
// (scope, name) pair it can touch is backed in 9.2.2 — present in the binary's
// registration literals / read keys or in a captured UCS snapshot — and its
// consumer and intended value are the ones already established on the
// bootstrap/customize path. Declarations whose names have no 9.2.2 backing
// (the defensive name scatter) stay bootstrap/customize-only: they are no-ops
// here, and older Spotify versions still need them there. Scoped declarations
// already subsumed by a scope removal below (adonappopen's enabled /
// background_refresh_frequency_seconds, embeddednpv's foreground_enabled /
// music_track_change_enabled) are not repeated.
private let v3PropertyReplacements = [
    // capping — removing the assignment is what disables the cap; the same
    // removals already run on the bootstrap path. enable_common_capping is
    // also read from ios-feature-lyrics by the lyrics repository.
    EeveePropertyReplacement(name: "enable_common_capping", modification: .remove),
    EeveePropertyReplacement(name: "enable_pns_common_capping", modification: .remove),
    EeveePropertyReplacement(name: "enable_pick_and_shuffle_common_capping", modification: .remove),
    EeveePropertyReplacement(name: "enable_pick_and_shuffle_dynamic_cap", modification: .remove),
    EeveePropertyReplacement(name: "pick_and_shuffle_timecap", modification: .remove),

    // Free on-demand / MFT Plus queue gating and the playback timeout
    // (the deadends UI pair is assigned true in the 9.1.76 snapshot; the
    // timeout action is assigned "Pause" there and is set to "Nothing").
    EeveePropertyReplacement(name: "enable_free_on_demand_experiment", modification: .remove),
    EeveePropertyReplacement(name: "enable_mft_plus_queue", modification: .remove),
    EeveePropertyReplacement(name: "enable_mft_plus_extended_queue", modification: .remove),
    EeveePropertyReplacement(name: "enable_playback_timeout_service", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_playback_timeout_error_ui", modification: .setBool(false)),
    EeveePropertyReplacement(name: "playback_timeout_action", modification: .setEnum("Nothing")),

    // Queue feature scope (all 11 of its 9.2.2 properties are backed).
    EeveePropertyReplacement(scope: "ios-feature-queue", modification: .remove),

    // Ad scopes whose 9.2.2 property sets are backed. Removing the scope's
    // assignments leaves the ad services on their no-config defaults, as on
    // the bootstrap path.
    EeveePropertyReplacement(scope: "ios-ad-on-app-open", modification: .remove),
    EeveePropertyReplacement(scope: "ios-feature-adonappopen", modification: .remove),
    EeveePropertyReplacement(scope: "ios-feature-marquee", modification: .remove),
    EeveePropertyReplacement(scope: "ios-feature-leavebehindadsbase", modification: .remove),
    EeveePropertyReplacement(scope: "ios-feature-instreamads", modification: .remove),
    EeveePropertyReplacement(scope: "ios-adsembedded-embeddedctaelements-impl", modification: .remove),
    EeveePropertyReplacement(scope: "ios-adsnowplaying-embeddednpv-impl", modification: .remove),
    EeveePropertyReplacement(scope: "ios-adsplatform-elementimpl", modification: .remove),
    EeveePropertyReplacement(scope: "ios-system-adssponsoredcontext", modification: .remove),
    EeveePropertyReplacement(scope: "ios-feature-adsswift", modification: .remove),
    EeveePropertyReplacement(scope: "ios-feature-adsidentitytracking", modification: .remove),

    // Ads base infrastructure toggles.
    EeveePropertyReplacement(name: "enable_ads_connect_state_observer", scope: "ios-feature-adsbase", modification: .setBool(false)),
    EeveePropertyReplacement(name: "enable_minimal_preroll_management", scope: "ios-feature-adsbase", modification: .setBool(false)),

    // Leave-behind / Now Playing ad surfaces.
    EeveePropertyReplacement(name: "embedded_npv_video_show_with_canvas", scope: "ios-feature-adsnowplayingui", modification: .forceBool(false)),
    EeveePropertyReplacement(name: "unified_leavebehind_npv_scroll_music_enabled", scope: "ios-nowplaying-scroll-impl", modification: .forceBool(false)),
    EeveePropertyReplacement(name: "unified_leavebehind_npv_scroll_podcast_enabled", scope: "ios-nowplaying-scroll-impl", modification: .forceBool(false)),
    EeveePropertyReplacement(name: "use_unified_leavebehind_fetch", scope: "ios-feature-embeddedplaylist", modification: .forceBool(false)),
    EeveePropertyReplacement(name: "music_npv_leavebehinds_enabled", modification: .setBool(false)),
    EeveePropertyReplacement(name: "show_skip_button_during_skippable_ads", modification: .setBool(true)),

    // Search page ads & promotions (all three assigned true in snapshots).
    EeveePropertyReplacement(name: "prompted_playlist_merchandizing_enabled", scope: "ios-feature-search", modification: .setBool(false)),
    EeveePropertyReplacement(name: "social_proof_plays_in_search_enabled", scope: "ios-feature-search", modification: .setBool(false)),
    EeveePropertyReplacement(name: "video_carousel_section_enabled", scope: "ios-feature-search", modification: .setBool(false)),

    // Scoped upsells (ReinventFree / media quality / listening parties / Jam).
    EeveePropertyReplacement(name: "is_promo_cta_enabled", scope: "ios-reinventfree-contextualupsellpremiumpromo-impl", modification: .forceBool(false)),
    EeveePropertyReplacement(name: "enable_video_time_cap_upsell", scope: "ios-reinventfree-controllerui-impl", modification: .forceBool(false)),
    EeveePropertyReplacement(name: "enable_video_time_cap_upsell_on_search", scope: "ios-reinventfree-controllerui-impl", modification: .forceBool(false)),
    EeveePropertyReplacement(name: "music_video_upsell_enabled", scope: "ios-reinventfree-timecappivot-impl", modification: .forceBool(false)),
    EeveePropertyReplacement(name: "is_gbb_upsell_enabled", scope: "ios-settings-mediaqualitypageplugin-impl", modification: .forceBool(false)),
    EeveePropertyReplacement(name: "should_show_pigeon_upsell", scope: "ios-settings-mediaqualitypageplugin-impl", modification: .forceBool(false)),
    EeveePropertyReplacement(name: "preview_ended_upsell_enabled", scope: "ios-system-listeningparties", modification: .forceBool(false)),
    EeveePropertyReplacement(
        name: ServerSidedFeaturePolicy.premiumGatedJamEntryPoint.name,
        scope: ServerSidedFeaturePolicy.premiumGatedJamEntryPoint.scope,
        modification: .forceBool(false)
    ),

    // Playback settings companions to the crossfade set (automix on, and
    // gapless read from the local prefs rather than the server's settings).
    EeveePropertyReplacement(name: "automix_enabled", scope: "ios-feature-settings", modification: .forceBool(true)),
    EeveePropertyReplacement(name: "use_playback_settings_gapless", scope: "ios-feature-settings", modification: .forceBool(false)),

    // Lyrics share — the two share gates actually registered in 9.2.2
    // (both assigned true in the snapshots); forceBool also seeds them
    // when a free account's response omits them.
    EeveePropertyReplacement(name: "enable_share_link_preview_uploads", scope: "ios-feature-lyrics", modification: .forceBool(true)),
    EeveePropertyReplacement(name: "enable_sharing_v2", scope: "ios-feature-lyrics", modification: .forceBool(true))
]

/// Rewrites 9.2's remote configuration (remote-config-resolver/v3/configuration),
/// a serialized `ResolveResponse`. On 9.2 it replaces the bootstrap and customize
/// responses modifyRemoteConfiguration rewrites, so propertyReplacements does
/// when the bytes are not that proto or nothing changed, so the caller leaves the
/// response untouched.
func rewriteRemoteConfigurationData(_ data: Data) -> Data? {
    guard var response = try? ResolveResponse(serializedBytes: data),
          !response.configuration.assignedValues.isEmpty else { return nil }

let replacements = EeveeCrossfade.replacements + v3PropertyReplacements + [lyricsHasLyricsCheckBypass] + [
        // 9.2's remote config can flip automix off even though ios-feature-settings.
        // automix_enabled is forced above; keep the Playback settings row visible.
        EeveePropertyReplacement(name: "automix_enabled", scope: "ios-feature-settings", modification: .forceBool(true))
    ] + (pixieCompanionPresent ? offlineBackupReplacements : [])
    func summary() -> String {
        replacements.compactMap { replacement in
            guard let scope = replacement.scope, let name = replacement.name else { return nil }
            let value = response.configuration.assignedValues.first {
                $0.propertyID.scope == scope && $0.propertyID.name == name
            }
            return "\(scope).\(name)=\(value.map { "\($0.boolValue.value)" } ?? "absent")"
        }.joined(separator: " ")
    }

    let before = response.configuration.assignedValues
    let beforeSummary = summary()
    applyPropertyReplacements(replacements, to: &response.configuration.assignedValues)
    guard response.configuration.assignedValues != before else {
        writeDebugLog("[RemoteConfig] Nothing to change: \(beforeSummary)")
        return nil
    }
    writeDebugLog("[RemoteConfig] Rewrote \(before.count) values; before[\(beforeSummary)] after[\(summary())]")
    return try? response.serializedData()
}

private func applyPropertyReplacements(_ replacements: [EeveePropertyReplacement], to values: inout [AssignedValue]) {
    for replacement in replacements {
        let matchingIndices = values.indices.filter({ index in
            let value = values[index]
            let nameMatches = replacement.name.map { value.propertyID.name == $0 } ?? true
            let scopeMatches = replacement.scope.map { value.propertyID.scope == $0 } ?? true
            return nameMatches && scopeMatches
        })

        if matchingIndices.isEmpty, case .forceBool(let newValue) = replacement.modification,
           let name = replacement.name, let scope = replacement.scope {
            values.append(AssignedValue.with {
                $0.propertyID = AssignedIdentifier.with { $0.scope = scope; $0.name = name }
                $0.boolValue = BoolValue.with { $0.value = newValue }
            })
            continue
        }

        for index in matchingIndices.sorted(by: >) {
            switch replacement.modification {
            case .remove:
                values.remove(at: index)

            case .setBool(let newValue):
                values[index].boolValue = BoolValue.with { $0.value = newValue }

            case .setEnum(let newValue):
                values[index].enumValue = EnumValue.with { $0.value = newValue }

            case .forceBool(let newValue):
                values[index].boolValue = BoolValue.with { $0.value = newValue }
            }
        }
    }
}

func isCohortAdOrUpsellFlag(scope: String, name: String) -> Bool {
    if name.hasPrefix("disable_") || name.contains("dismissible") || name.contains("skip_button") {
        return false
    }
    let tokens = "\(scope).\(name)".split { !$0.isLetter && !$0.isNumber }.map(String.init)
    let adTokens: Set<String> = [
        "ad", "ads", "adsbase", "adsswift", "adonappopen", "instreamads",
        "leavebehind", "leavebehinds", "leavebehindadsbase", "marquee",
        "upsell", "upsells", "sponsored", "adssponsoredcontext", "realtimead"
    ]
    return tokens.contains { adTokens.contains($0) }
}

/// Rewrites a serialized `AccountAttributesResponse` to Premium, using the same
/// attribute policy as every other premium patch. Returns nil when the bytes are
/// not that proto, so the caller leaves the response untouched.
func rewriteAccountAttributesData(_ data: Data) -> Data? {
    guard var response = try? AccountAttributesResponse(serializedBytes: data) else { return nil }
    guard !response.accountAttributes.isEmpty else { return nil }

    func describe(_ key: String) -> String {
        response.accountAttributes[key].map { "\($0.value.map { "\($0)" } ?? "nil")" } ?? "absent"
    }
    func summary() -> String {
        "on-demand=\(describe("on-demand")) player-license=\(describe("player-license")) type=\(describe("type"))"
    }

    let before = summary()
    modifyAttributes(&response.accountAttributes)
    writeDebugLog(
        "[Attributes] Rewrote \(response.accountAttributes.count) account attributes; "
        + "before[\(before)] after[\(summary())]"
    )
    return try? response.serializedData()
}

private func modifyAttributes(_ attributes: inout [String: AccountAttribute]) {
    let serverAuthoritativeAttributes = Dictionary(
        uniqueKeysWithValues: ServerSidedFeaturePolicy.serverAuthoritativeAccountAttributes
            .compactMap { name in attributes[name].map { (name, $0) } }
    )

    let oneYearFromNow = Calendar.current.date(byAdding: .year, value: 1, to: Date())!
    
    let formatter = ISO8601DateFormatter()
    formatter.timeZone = TimeZone(abbreviation: "UTC")
    
    attributes["ads"] = AccountAttribute.with {
        $0.boolValue = false
    }
    
    attributes["ab-ad-player-targeting"] = AccountAttribute.with {
        $0.stringValue = "0"
    }
    
    attributes["allow-advertising-id-transmission"] = AccountAttribute.with {
        $0.boolValue = false
    }
    
    attributes["restrict-advertising-id-transmission"] = AccountAttribute.with {
        $0.boolValue = true
    }

    attributes["can_use_superbird"] = AccountAttribute.with {
        $0.boolValue = true
    }

    attributes["enable-crossfade-product-state"] = AccountAttribute.with {
        $0.stringValue = "1"
    }

    attributes["enable-gapless-product-state"] = AccountAttribute.with {
        $0.stringValue = "1"
    }

    attributes["catalogue"] = AccountAttribute.with {
        $0.stringValue = "premium"
    }

    attributes["product"] = AccountAttribute.with {
        $0.stringValue = "premium"
    }

    attributes["financial-product"] = AccountAttribute.with {
        $0.stringValue = "pr:premium,tc:0"
    }

    attributes["is-eligible-premium-unboxing"] = AccountAttribute.with {
        $0.boolValue = true
    }

    attributes["name"] = AccountAttribute.with {
        $0.stringValue = "Spotify Premium"
    }

    attributes["nft-disabled"] = AccountAttribute.with {
        $0.stringValue = "1"
    }

    attributes["on-demand"] = AccountAttribute.with {
        $0.boolValue = true
    }

    attributes["payments-initial-campaign"] = AccountAttribute.with {
        $0.stringValue = "default"
    }

    attributes["player-license"] = AccountAttribute.with {
        $0.stringValue = "premium"
    }

    attributes["player-license-v2"] = AccountAttribute.with {
        $0.stringValue = "premium"
    }

    attributes["product-expiry"] = AccountAttribute.with {
        $0.stringValue = formatter.string(from: oneYearFromNow)
    }

    attributes["shuffle-eligible"] = AccountAttribute.with {
        $0.boolValue = true
    }

    attributes["streaming-rules"] = AccountAttribute.with {
        $0.stringValue = ""
    }

    attributes["subscription-enddate"] = AccountAttribute.with {
        $0.stringValue = formatter.string(from: oneYearFromNow)
    }

    attributes["type"] = AccountAttribute.with {
        $0.stringValue = "premium"
    }

    attributes["unrestricted"] = AccountAttribute.with {
        $0.boolValue = true
    }

    // Product-state consolidation:
    // these keys used to be forced only at the SPTCoreProductState getter
    // surface (EeveePremiumForce), so consumers reading the product-state
    // store directly (values() dictionaries, the C++ core) still saw the
    // server's values while getter consumers saw the forced ones. Setting
    // them here, at the source the store is built from, gives every reader
    // the same value; the getter allowlist now only keeps
    // "previous-streaming-rules", which the attribute map cannot express.
    // Values are byte-identical to the old getter forcing.
    attributes["audio-ad-frequency"] = AccountAttribute.with {
        $0.stringValue = "0"
    }

    attributes["video-ad-frequency"] = AccountAttribute.with {
        $0.stringValue = "0"
    }

    attributes["ad-formats"] = AccountAttribute.with {
        $0.stringValue = ""
    }

    attributes["shuffle"] = AccountAttribute.with {
        $0.stringValue = "0"
    }

    attributes["shuffle-mode"] = AccountAttribute.with {
        $0.stringValue = "0"
    }

    // Server pushes these to trigger ForcedLogoutDaemon /
    // AccessTokenRevokerDaemon. Empty at the source neutralizes the push
    // for every product-state reader, not just the ObjC getters.
    attributes["forced_logout"] = AccountAttribute.with {
        $0.stringValue = ""
    }

    attributes["forced_logout_abroad_since"] = AccountAttribute.with {
        $0.stringValue = ""
    }

    attributes["force_logout"] = AccountAttribute.with {
        $0.stringValue = ""
    }

    attributes["logout_required"] = AccountAttribute.with {
        $0.stringValue = "0"
    }

    attributes["session_invalidated"] = AccountAttribute.with {
        $0.stringValue = "0"
    }

    // Premium-vs-free product-state deltas. boolValue serializes as "0"/"1".
    attributes["high-bitrate"] = AccountAttribute.with {
        $0.boolValue = true
    }

    // audio-quality left unforced: Very High fails to stream on a free entitlement.

    attributes["loudness-levels"] = AccountAttribute.with {
        $0.stringValue = "1:-5.0,0.0,3.0:-2.0"
    }

    attributes["pick-and-shuffle"] = AccountAttribute.with {
        $0.boolValue = false
    }

    attributes["mixing-tools"] = AccountAttribute.with {
        $0.stringValue = "EDIT"
    }

    attributes["your-library-tags"] = AccountAttribute.with {
        $0.boolValue = true
    }

    // Unknown purpose; premium sets these to 1.
    attributes["libspotify"] = AccountAttribute.with {
        $0.boolValue = true
    }

    attributes["mobile"] = AccountAttribute.with {
        $0.boolValue = true
    }

    attributes.removeValue(forKey: "payment-state")
    attributes.removeValue(forKey: "last-premium-activation-date")
    
    // Modern logout prevention (Spotify 9.1.22+)
    // Removing these forces the app to rely on the static premium attributes we set
    // and prevents it from performing "Smart Shuffle" or "Trial" validation logic
    // that often triggers a background logout.
    attributes.removeValue(forKey: "on-demand-trial")
    attributes.removeValue(forKey: "on-demand-trial-in-progress")
    attributes.removeValue(forKey: "smart-shuffle")
    
    // Additional keys that can trigger backend validation mismatches or premium popups
    attributes.removeValue(forKey: "at-signal")
    attributes.removeValue(forKey: "feature-set-id-masked")
    attributes.removeValue(forKey: "strider-key")
    attributes.removeValue(forKey: "is-eligible-for-trial")
    attributes.removeValue(forKey: "is-eligible-for-upsell")
    attributes.removeValue(forKey: "upsell-state")
    attributes.removeValue(forKey: "ad-session-persistence")
    attributes.removeValue(forKey: "ad-formats-preroll-video")
    
    for i in 1...100 {
        attributes.removeValue(forKey: "is-premium-eligible-v\(i)")
    }
    attributes.removeValue(forKey: "is-premium-eligible")

    // Restore the real account entitlements after all client-side Premium
    // mutations. Missing values remain missing instead of being synthesized.
    for name in ServerSidedFeaturePolicy.serverAuthoritativeAccountAttributes {
        if let original = serverAuthoritativeAttributes[name] {
            attributes[name] = original
        } else {
            attributes.removeValue(forKey: name)
        }
    }

// Apply offline account overrides for local playlist sync or Pixie companion
let needsLocalSyncOffline = UserDefaults.patchType.isPatching && LocalPlaylistDownload.launchEnabled

if needsLocalSyncOffline || pixieCompanionPresent {
    attributes["offline"] = AccountAttribute.with { $0.boolValue = true }
    
    if needsLocalSyncOffline {
        writeDebugLog("[LOCAL_SYNC] Applied offline account override")
    }
    
    if pixieCompanionPresent {
        // Pixie companion (native offline downloads): on Spotify 9.2 the offline core reads these four
        // entitlements from this response, not from the product-state objects Pixie also rewrites.
        attributes["can-use-offline"] = AccountAttribute.with { $0.boolValue = true }
        attributes["max-offline-tracks"] = AccountAttribute.with { $0.longValue = 10_000 }
        attributes["max-offline-downloads-per-device"] = AccountAttribute.with { $0.longValue = 10_000 }
        // Offline Backup: the server sends offline-backup = DISABLED. key-caching-auto-offline stays the server's:
        // forcing it on made Spotify ask for an automatic offline token, which the server refused (7028), and
        // Spotify then turned Offline access off.
        // Spotify 9.2.6 and later serve the backup list (spotify:list:offline-playable:all) only for UNRESTRICTED:
        // with ENABLED the core answers it with 404 and Your Library shows no row.
        let unrestricted = EeveeSpotify.spotifyVersion.compare("9.2.6", options: .numeric) != .orderedAscending
        attributes["offline-backup"] = AccountAttribute.with { $0.stringValue = unrestricted ? "UNRESTRICTED" : "ENABLED" }
    }
}
}

// Pixie (native downloads) is loaded next to Eevee.
let pixieCompanionPresent: Bool =
    dlsym(UnsafeMutableRawPointer(bitPattern: -2), "SAPUpdateArtistDownloadsExternal") != nil
