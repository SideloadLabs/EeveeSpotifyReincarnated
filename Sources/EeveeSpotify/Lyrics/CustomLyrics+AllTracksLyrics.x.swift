import Orion
import UIKit

private var shouldOverrideLocalTrackURI = false

// 9.1.x+ counterpart of SPTPlayerTrackHook's metadata() forcing, below.
// The original hook sits in LyricsErrorHandlingGroup, which the 9.1.x init
// path never activates — so on current Spotify the has_lyrics injection
// never happened, and for tracks without official lyrics the client never
// issued the /color-lyrics/v2 request Eevee replaces. The target is
// verified present in the 9.2.2 binary: SPTPlayerTrack is in the ObjC
// class list and implements metadata()/setMetadata:/URI, and "has_lyrics"
// appears among its track metadata keys. Only metadata() is hooked here:
// the original's URI() behavior (local-track override + prefetch trigger)
// stays legacy-only, as 9.1.x has its own prefetch path and the override
// was never active there. Activated from the 9.1.x init path only when a
// custom lyrics source is selected (lyricsSource.isReplacingLyrics).
//
// This is deliberately separate from SPTPlayerTrackLyricsAvailabilityHook
// (NativeLyricsAvailability): that hook marks only tracks with saved
// offline lyrics, for the native preview, and its group is only activated
// while the offline feature is active. This hook instead makes the client
// request lyrics at all when a custom source replaces Spotify's, so the
// two have opposite defaults and different activation conditions.
class SPTPlayerTrackAvailabilityHook: ClassHook<NSObject> {
    typealias Group = LyricsAvailabilityGroup
    static let targetName = "SPTPlayerTrack"

    // NSDictionary, not [String: String], for the same reason as
    // SPTPlayerTrackLyricsAvailabilityHook: track metadata is read very
    // often, and a Swift dictionary would be bridged in and out on every
    // call. The mutable copy is only taken when the flag actually changes.
    func metadata() -> NSDictionary {
        let meta = orig.metadata()
        let current = meta["has_lyrics"]
        // Already true (some builds answer with a number, not the string
        // "true"): return the original dictionary untouched — this method is
        // read on every playback tick, so it must not copy for a no-op.
        if let text = current as? String, text == "true" { return meta }
        if let number = current as? NSNumber, number.boolValue { return meta }
        guard let marked = meta.mutableCopy() as? NSMutableDictionary else { return meta }
        marked["has_lyrics"] = "true"
        return marked
    }
}

// SPTPlayerTrack metadata hooks not compatible with 9.1.x
class SPTPlayerTrackHook: ClassHook<NSObject> {
    typealias Group = LyricsErrorHandlingGroup  // Not activated for 9.1.x
    static let targetName = EeveeSpotify.hookTarget == .v90
        ? "SPTPlayerTrackImplementation"
        : "SPTPlayerTrack"

    func metadata() -> [String: String] {
        var meta = orig.metadata()
        meta["has_lyrics"] = "true"
        return meta
    }
    
    func URI() -> NSURL? {
        let uri = orig.URI()

        guard shouldOverrideLocalTrackURI,
              let absoluteString = uri?.absoluteString,
              absoluteString.isLocalTrackIdentifier else {

            // Trigger a background lyrics prefetch as soon as the track URI is
            // observed — well before Spotify fires its /color-lyrics/v2 request.
            if let uriString = uri?.absoluteString,
               uriString.hasPrefix("spotify:track:") {
                let trackId = uriString.replacingOccurrences(of: "spotify:track:", with: "")
                if !trackId.isEmpty {
                    prefetchLyricsIfNeeded(trackId: trackId)
                }
            }

            return uri
        }

        return NSURL(string: "spotify:track:")!
    }
}

// LyricsScrollProvider not compatible with 9.1.x
class LyricsScrollProviderHook: ClassHook<NSObject> {
    typealias Group = LyricsErrorHandlingGroup  // Not activated for 9.1.x
    static let targetName = "Lyrics_CoreImpl.LyricsScrollProvider"
    
    func isEnabledForTrack(_ track: SPTPlayerTrack) -> Bool {
        return true
    }
}

// NPVScrollViewController not compatible with 9.1.x  
class NPVScrollViewControllerHook: ClassHook<NSObject> {
    typealias Group = LyricsErrorHandlingGroup  // Not activated for 9.1.x (moved from ModernLyricsGroup)
    static var targetName = "NowPlaying_ScrollImpl.NPVScrollViewController"

    func viewWillAppear(_ animated: Bool) {
        shouldOverrideLocalTrackURI = true
        orig.viewWillAppear(animated)
    }
    
    func viewWillDisappear(_ animated: Bool) {
        shouldOverrideLocalTrackURI = false
        orig.viewWillDisappear(animated)
    }
}

// V91-compatible version of NPVScrollViewController hook
class NPVScrollViewControllerV91Hook: ClassHook<NSObject> {
    typealias Group = V91LyricsGroup
    static var targetName = "NowPlaying_ScrollImpl.NPVScrollViewController"

    func viewWillAppear(_ animated: Bool) {
        shouldOverrideLocalTrackURI = true
        // F3 (design §3.9, firing point P3): if the NPV opens before
        // the track-change job started, start it now — the
        // request-first fallback behind P1. A no-op when the cascade
        // is off or a job for the track already exists.
        if let trackId = KaraokePlaybackTracker.shared.currentTrackId() {
            CascadeJobCenter.shared.ensureJob(trackId: trackId)
        }
        orig.viewWillAppear(animated)
    }
    
    func viewWillDisappear(_ animated: Bool) {
        shouldOverrideLocalTrackURI = false
        orig.viewWillDisappear(animated)
    }
}

class NowPlayingScrollViewControllerHook: ClassHook<NSObject> {
    typealias Group = LegacyLyricsGroup
    static var targetName = EeveeSpotify.hookTarget == .v91
        ? "UIView" // Dummy target for 9.1.6
        : "NowPlaying_ScrollImpl.NowPlayingScrollViewController"
    
    func nowPlayingScrollViewModelWithDidLoadComponentsFor(
        _ track: SPTPlayerTrack,
        withDifferentProviders: Bool,
        scrollEnabledValueChanged: Bool
    ) -> NowPlayingScrollViewController {
        let controller = orig.nowPlayingScrollViewModelWithDidLoadComponentsFor(
            track,
            withDifferentProviders: withDifferentProviders,
            scrollEnabledValueChanged: scrollEnabledValueChanged
        )
        
        if !scrollEnabledValueChanged {
            controller.scrollEnabled = true
            controller.nowPlayingScrollViewModelDidChangeScrollEnabledValue()
        }
        
        return controller
    }
}
