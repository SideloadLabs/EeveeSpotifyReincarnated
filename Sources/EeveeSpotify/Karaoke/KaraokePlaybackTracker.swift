import EeveeSpotifyC
import Foundation
import ObjectiveC.runtime

extension Notification.Name {
    /// Posted on the main queue when playback pauses/resumes, the track changes, or a paused player seeks.
    static let eeveeKaraokePlaybackChanged = Notification.Name("EeveeKaraokePlaybackChanged")
}

/// Tracks live playback position and the current track's Spotify ID, for the karaoke overlay's animation
/// loop.
final class KaraokePlaybackTracker {
    static let shared = KaraokePlaybackTracker()

    private let queue = DispatchQueue(label: "com.eevee.karaoke.playback")

    private var lastPosition: Double = 0
    private var lastPositionStamp: TimeInterval = 0
    private var lastPlaybackSpeed: Double = 1.0
    private var lastIsPlaying: Bool = false
    private var lastEngineSpeed: Double = 1.0
    private var lastSpeedIncludesEngine: Bool = true
    private var correction: Double = 0
    private var correctionStamp: TimeInterval = 0
    private let correctionDuration: TimeInterval = 0.5
    private var lastTrackId: String?
    // Only ever set from the player observer, unlike lastTrackId (which a lyrics fetch also sets).
    private var observedTrackId: String?
    // The player last reported a podcast, an ad or a local file.
    private var playsOtherItem = false
    private weak var player: AnyObject?

    private var didDumpStateShape = false

    private init() {}

    /// The player object behind the state reports; it is another one after logging out and in.
    func notePlayer(_ player: AnyObject) {
        guard player.responds(to: Selector(("seekTo:"))) else { return }
        queue.async { self.player = player }
    }

    /// Sends the song to a position. False when another song plays by now or the player is not known.
    func seek(toMs positionMs: Int, trackId: String) -> Bool {
        let player: AnyObject? = queue.sync { observedTrackId == trackId ? self.player : nil }
        guard let player, EeveeInvokeSeekEsperanto(player, Double(positionMs) / 1000) else {
            writeDebugLog("[Karaoke] cannot seek: player \(player == nil ? "unknown or on another song" : "refused")")
            return false
        }
        return true
    }

    /// Call from the player-state-change observer with the raw state object.
    func processStateChange(state: AnyObject) {
        // All stored state is confined to `queue` (see the accessors below); this callback arrives on
        // arbitrary player-observer threads.
        let shouldDumpStateShape = queue.sync { () -> Bool in
            if didDumpStateShape { return false }
            didDumpStateShape = true
            return true
        }
        if shouldDumpStateShape {
            karaokeDumpClassMethods("playerState", of: state)
        }

        func safeValue(_ key: String) -> Any? {
            guard state.responds(to: Selector(key)) else { return nil }
            return state.value(forKey: key)
        }

        let trackObj = safeValue("track") as AnyObject?
        let uriObj: Any? = trackObj.flatMap { obj -> Any? in
            guard obj.responds(to: Selector("URI")) else { return nil }
            return obj.value(forKey: "URI")
        }
        let uriString: String = {
            if let s = uriObj as? String { return s }
            if let u = uriObj as? URL { return u.absoluteString }
            return ""
        }()

        let isAdFlag = ( trackObj?.responds(to: Selector(("isAd"))) == true )
            ? (trackObj?.value(forKey: "isAd") as? Bool ?? false)
            : false
        if isAdFlag || uriString.hasPrefix("spotify:ad:") {
            writeDebugLog("[ORACLE][AD_LEAK] Player entered ad track! uri=\(uriString) isAd=\(isAdFlag)")
        }

        // spotify:track:<id> — same extraction style used elsewhere in the
        // codebase for episode URIs (extractEpisodeID in SponsorBlockSkipper).
        let trackId: String? = uriString.hasPrefix("spotify:track:")
            ? String(uriString.dropFirst("spotify:track:".count))
            : nil

        // Stored before the track ID is published below, so whoever sees the ID finds them.
        if let trackId, let track = trackObj {
            func text(_ key: String) -> String? {
                guard track.responds(to: Selector(key)) else { return nil }
                return track.value(forKey: key) as? String
            }
            let artists = text("spt_artistsString") ?? ""
            PlayerReportedTrack.shared.record(
                trackId: trackId,
                title: text("trackTitle"),
                artist: artists.isEmpty ? text("artistName") : artists,
                duration: (safeValue("duration") as? NSNumber)?.doubleValue
            )
        }

        let snapshot = queue.sync { (lastPosition, lastPlaybackSpeed, lastIsPlaying) }
        let positionRaw: Double = (safeValue("position") as? NSNumber)?.doubleValue ?? snapshot.0
        let playbackSpeed: Double = (safeValue("playbackSpeed") as? NSNumber)?.doubleValue ?? snapshot.1
        // A paused song can still be reported as playing (SpeedPitchClock reads both too).
        let isPlaying: Bool = ((safeValue("isPlaying") as? Bool) ?? snapshot.2)
            && (safeValue("isPaused") as? Bool) != true

        // A state whose item is not a music track (podcast episode, ad, local file)
        // means the previous track's lyrics no longer apply.
        let isNonTrackItem = trackId == nil && !uriString.isEmpty

        queue.async {
            let nowStamp = self.uptimeSec()
            let previousIsPlaying = self.lastIsPlaying
            let previousPosition = self.lastPosition

            var newCorrection = 0.0
            if self.lastPositionStamp != 0, self.lastIsPlaying, isPlaying,
               let trackId = trackId, trackId == self.lastTrackId {
                let previousEstimate = self.lastPosition
                    + (nowStamp - self.lastPositionStamp) * self.effectiveSpeed()
                let displayedBefore = previousEstimate + self.currentCorrection(at: nowStamp)
                let delta = displayedBefore - positionRaw
                if abs(delta) > 0.01 && abs(delta) < 0.5 { newCorrection = delta }
            }
            self.correction = newCorrection
            self.correctionStamp = nowStamp

            let engine = SpeedPitch.speedAvailable ? SpeedPitch.speed : 1.0
            self.lastEngineSpeed = engine > 0 ? engine : 1.0
            // Is the engine's speed already part of the reported playbackSpeed?
            self.lastSpeedIncludesEngine = abs(self.lastEngineSpeed - 1) < 0.001
                || abs(playbackSpeed / self.lastEngineSpeed - 1) < 0.05

            self.lastPosition = positionRaw
            self.lastPositionStamp = nowStamp
            self.lastPlaybackSpeed = playbackSpeed
            self.lastIsPlaying = isPlaying

            let previousTrackId = self.lastTrackId
            let previousObservedTrackId = self.observedTrackId
            if let trackId = trackId, !trackId.isEmpty {
                self.lastTrackId = trackId
                self.observedTrackId = trackId
                self.playsOtherItem = false
            } else if isNonTrackItem {
                self.playsOtherItem = true
                self.lastTrackId = nil
                self.observedTrackId = nil
            }
            // Button visibility follows the track, so tell it when the track changes.
            if self.lastTrackId != previousTrackId || self.observedTrackId != previousObservedTrackId {
                KaraokeLyricsStore.shared.notify()
            }
            // Offline, the new song's saved lyrics fill the custom lyrics button and the
            // lyrics header (no-op online).
            if let trackId = self.observedTrackId, trackId != previousObservedTrackId {
                publishSavedLyrics(trackId: trackId)
                // F3 (design §4.6, firing point P1): a new playing track starts its cascade job now, so
                // completions are ready before the NPV opens.
                DispatchQueue.global(qos: .utility).async {
                    CascadeJobCenter.shared.notePlayingTrack(trackId)
                }
            }
            // The lyrics view stops its timer while paused, so it still needs one event for a seek in
            // that state and for the play/pause transitions that start or stop the timer.
            let notifyPlayback = previousIsPlaying != self.lastIsPlaying
                || self.lastTrackId != previousTrackId
                || (!self.lastIsPlaying && abs(positionRaw - previousPosition) > 0.05)
            if notifyPlayback {
                DispatchQueue.main.async {
                    NotificationCenter.default.post(name: .eeveeKaraokePlaybackChanged, object: nil)
                }
            }
        }
    }

    /// A lyrics request names the playing track only while the player observer has reported
    /// nothing: Spotify also asks lyrics for the songs around the playing one, and around a podcast.
    func updateTrackIdFromLyricsFetch(_ trackId: String) {
        guard !trackId.isEmpty else { return }
        queue.async {
            guard !self.playsOtherItem, self.lastTrackId != trackId else { return }
            self.lastTrackId = trackId
            if self.observedTrackId == nil { KaraokeLyricsStore.shared.notify() }
        }
    }

    /// Estimated current playback position in milliseconds, interpolated between actual state-change
    /// callbacks the same way SponsorBlockSkipper does — needed because callbacks don't fire every frame.
    func currentPositionMs() -> Int {
        queue.sync {
            let now = uptimeSec()
            let elapsed = (lastPositionStamp == 0) ? 0 : (now - lastPositionStamp)
            let estSeconds = lastIsPlaying
                ? lastPosition + elapsed * effectiveSpeed() + currentCorrection(at: now)
                : lastPosition
            return Int(max(0, estSeconds) * 1000)
        }
    }

    /// Call right before the engine's speed changes: the time since the last report went by at
    /// the old speed, and the new one must not be applied to it.
    func settleBeforeSpeedChange() {
        queue.sync {
            guard lastIsPlaying, lastPositionStamp != 0 else { return }
            let now = uptimeSec()
            lastPosition += (now - lastPositionStamp) * effectiveSpeed() + currentCorrection(at: now)
            lastPositionStamp = now
            correction = 0
        }
    }

    private func effectiveSpeed() -> Double {
        let engineNow = SpeedPitch.speedAvailable ? SpeedPitch.speed : 1.0
        guard engineNow > 0, lastEngineSpeed > 0 else { return lastPlaybackSpeed }
        // Left out of the report, the engine isn't playing this (Connect): the reported speed is the whole one.
        return lastSpeedIncludesEngine
            ? lastPlaybackSpeed * (engineNow / lastEngineSpeed)
            : lastPlaybackSpeed
    }

    private func currentCorrection(at now: TimeInterval) -> Double {
        guard correction != 0 else { return 0 }
        let remaining = 1 - (now - correctionStamp) / correctionDuration
        return remaining > 0 ? correction * remaining : 0
    }

    /// The track the player itself reports as playing, or nil when the observer hasn't reported one.
    func playerReportedTrackId() -> String? {
        queue.sync { observedTrackId }
    }

    /// The player's own track, or the one a lyrics request last named when the player reports none.
    func currentTrackId() -> String? {
        queue.sync { observedTrackId ?? lastTrackId }
    }

    func isPlaying() -> Bool {
        queue.sync { lastIsPlaying }
    }

    private func uptimeSec() -> TimeInterval {
        Double(DispatchTime.now().uptimeNanoseconds) / 1_000_000_000.0
    }
}
