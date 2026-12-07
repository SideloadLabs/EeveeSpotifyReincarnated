import Foundation
import UIKit

/// App-side glue for stage-A cascade prefetch (design §4.14, F3.5):
/// feeds the planner the two signals stage A has — the playing
/// track's changes (P1, forwarded by CascadeJobCenter) and Spotify's
/// own lyrics requests for tracks that are not playing (A2, from the
/// delivery routing) — and applies the planner's decisions to the
/// job center: start/upgrade prefetch jobs at the planned tier,
/// cancel the ones that fell out of the window, and re-plan when a
/// job settles or a wake-up comes due.
///
/// Everything here is behind the cascade settings: with the cascade
/// off, or the prefetch preset at `.off`, no signal is recorded and
/// nothing ever starts (§4.14). Prefetch only ever fetches custom
/// sources — the official endpoint is never requested by Eevee.
final class CascadePrefetchCenter {
    static let shared = CascadePrefetchCenter()

    private let queue = DispatchQueue(label: "com.eevee.cascade.prefetch")
    private var planner = CascadePrefetchPlanner(
        jitterProvider: { _ in TimeInterval.random(in: 0...CascadePrefetchPlanner.maxJitter) }
    )
    /// Prefetch jobs this center started that have not settled yet —
    /// the planner's concurrency input (§4.14 rule 1).
    private var activePrefetchTracks: Set<String> = []
    private var wakeItem: DispatchWorkItem?

    /// Word-sync harvest suppression for shallow prefetch tiers,
    /// consulted by the job center's fetcher on arbitrary queues:
    /// at distances ≥ 2 the design takes text + line sync only, so a
    /// shallow job must not claim the karaoke store's payload (§4.14
    /// depth table). Playback jobs are never suppressed.
    private let suppressionLock = NSLock()
    private var wordSyncSuppressedTracks: Set<String> = []

    private init() {
        NotificationCenter.default.addObserver(
            self, selector: #selector(applicationDidBecomeActive),
            name: UIApplication.didBecomeActiveNotification, object: nil
        )
    }

    // MARK: - Signals

    /// P1 forwarded: the playing track changed (or was first seen).
    func notePlayingTrack(_ trackId: String) {
        queue.async {
            self.syncConfiguration()
            self.planner.notePlayingTrack(trackId, at: Date())
            self.pump()
        }
    }

    /// A2: Spotify requested lyrics for a track the player does not
    /// report as playing.
    func noteLyricsRequestSignal(_ trackId: String) {
        queue.async {
            self.syncConfiguration()
            self.planner.noteSignal(trackId, at: Date())
            self.pump()
        }
    }

    /// A prefetch job hit a rate limit: the planner's doubling
    /// backoff applies to prefetch only (§4.14 rule 5).
    func noteRateLimit(_ source: LyricsSource) {
        queue.async {
            self.planner.noteRateLimit(source: source, at: Date())
            self.pump()
        }
    }

    func noteSourceSucceeded(_ source: LyricsSource) {
        queue.async { self.planner.noteSourceSucceeded(source: source) }
    }

    /// A job settled (from the job core, any queue): if it was one of
    /// ours, a concurrency slot freed up.
    func noteJobSettled(_ trackId: String) {
        queue.async {
            if self.activePrefetchTracks.remove(trackId) != nil {
                self.pump()
            }
        }
    }

    /// Settings changed (§4.11): the job center drops every job; the
    /// planner forgets its window and starts over from fresh signals.
    func invalidateAll() {
        queue.async {
            self.planner = CascadePrefetchPlanner(
                jitterProvider: { _ in TimeInterval.random(in: 0...CascadePrefetchPlanner.maxJitter) }
            )
            self.activePrefetchTracks = []
            self.cancelWake()
        }
        suppressionLock.lock()
        wordSyncSuppressedTracks = []
        suppressionLock.unlock()
    }

    // MARK: - Word-sync suppression (fetcher side)

    func setWordSyncSuppressed(_ suppressed: Bool, forTrack trackId: String) {
        suppressionLock.lock()
        if suppressed {
            wordSyncSuppressedTracks.insert(trackId)
        } else {
            wordSyncSuppressedTracks.remove(trackId)
        }
        suppressionLock.unlock()
    }

    func wordSyncAllowed(forTrack trackId: String) -> Bool {
        suppressionLock.lock()
        defer { suppressionLock.unlock() }
        return !wordSyncSuppressedTracks.contains(trackId)
    }

    // MARK: - Internals (queue only)

    @objc private func applicationDidBecomeActive() {
        queue.async { self.pump() }
    }

    private func syncConfiguration() {
        let options = UserDefaults.lyricsCascade
        planner.configure(
            enabled: options.enabled,
            preset: options.prefetchPreset,
            orderedSources: options.sources
        )
    }

    private func pump() {
        syncConfiguration()
        // §4.14 rule 6: no prefetch while the app is in the
        // background. Cancellations are still honoured; starts wait
        // for the next event or for the app becoming active.
        guard UIApplication.shared.applicationState == .active else {
            for trackId in planner.takePendingCancels() {
                applyCancel(trackId)
            }
            return
        }

        let plan = planner.plan(at: Date(), activeTrackIds: activePrefetchTracks)
        for trackId in plan.cancels {
            applyCancel(trackId)
        }
        for start in plan.starts {
            setWordSyncSuppressed(!start.tier.depth.includesWordSync, forTrack: start.trackId)
            if CascadeJobCenter.shared.startPrefetchJob(trackId: start.trackId, tier: start.tier) {
                activePrefetchTracks.insert(start.trackId)
                writeDebugLog(
                    "[Cascade] prefetch started for \(start.trackId) "
                        + "(sources: \(start.tier.sources.map(\.description).joined(separator: ", ")), "
                        + "depth: \(start.tier.depth))"
                )
            }
        }
        scheduleWake(at: plan.nextWakeAt)
    }

    private func applyCancel(_ trackId: String) {
        activePrefetchTracks.remove(trackId)
        setWordSyncSuppressed(false, forTrack: trackId)
        CascadeJobCenter.shared.cancelPrefetchJob(trackId: trackId)
    }

    private func scheduleWake(at date: Date?) {
        cancelWake()
        guard let date else { return }
        let item = DispatchWorkItem { [weak self] in
            self?.queue.async { self?.pump() }
        }
        wakeItem = item
        queue.asyncAfter(deadline: .now() + max(0, date.timeIntervalSinceNow), execute: item)
    }

    private func cancelWake() {
        wakeItem?.cancel()
        wakeItem = nil
    }
}
