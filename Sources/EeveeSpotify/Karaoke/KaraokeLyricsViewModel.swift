import SwiftUI

/// Keeps the open custom lyrics view in step with the playing track.
@available(iOS 15.0, *)
final class KaraokeLyricsViewModel: ObservableObject {
    @Published private(set) var trackId: String?
    @Published private(set) var lyrics: KaraokeLyricsDto?
    @Published private(set) var layouts: [KaraokeLineLayout] = []
    @Published private(set) var playbackPlan: KaraokePlaybackPlan?
    /// Bumped whenever the layouts change, so the rendered line views compare unequal and rebuild.
    @Published private(set) var layoutVersion = 0

    /// Timing correction in effect for the current track (global + per-track), and this track's own component
    /// of it.
    @Published private(set) var timingOffsetMs: Int = 0
    @Published private(set) var trackTimingOffsetMs: Int = 0

    private let onNoLyrics: () -> Void
    private var observer: NSObjectProtocol?
    private var retryWork: DispatchWorkItem?
    private var attempts = 0

    private let maxAttempts = 4
    /// While a source is still looking: some take longer than the attempts above.
    private let maxAttemptsWhileFetching = 10
    private let retryInterval: TimeInterval = 2.0

    init(trackId: String?, lyrics: KaraokeLyricsDto, onNoLyrics: @escaping () -> Void) {
        self.trackId = trackId
        self.onNoLyrics = onNoLyrics
        refreshTimingOffset()
        apply(lyrics)
        observer = NotificationCenter.default.addObserver(
            forName: .eeveeKaraokeLyricsChanged, object: nil, queue: .main
        ) { [weak self] _ in self?.sync() }
    }

    deinit {
        retryWork?.cancel()
        if let observer { NotificationCenter.default.removeObserver(observer) }
    }

    private func apply(_ lyrics: KaraokeLyricsDto?) {
        self.lyrics = lyrics
        let songIsRTL = lyrics?.isRTL ?? false
        layouts = lyrics?.lines.map { line in
            let direction = line.strongDirection
            return KaraokeLineLayout(words: line.words, isRTL: direction.map { $0 == .rightToLeft } ?? songIsRTL)
        } ?? []
        playbackPlan = lyrics.map { KaraokePlaybackPlan(lyrics: $0, options: UserDefaults.karaokeOptions) }
        layoutVersion += 1
    }

    private func sync() {
        guard let playing = KaraokePlaybackTracker.shared.currentTrackId() else {
            closeIfNoSongFollows()
            return
        }

        let stored = KaraokeLyricsStore.shared.lyrics(forTrackId: playing)
        if playing != trackId {
            retryWork?.cancel()
            retryWork = nil
            attempts = 0
            trackId = playing
            refreshTimingOffset()
            apply(stored)
        } else if let stored, CascadeLyrics.channelBShouldUpgrade(current: lyrics, stored: stored) {
            // Same track, better payload (audit B-4): real word sync that landed after this view opened
            // replaces the line-timing fill it started with, in the same session.
            apply(stored)
        }

        if lyrics == nil {
            fetchMissingLyrics()
        } else {
            retryWork?.cancel()
            retryWork = nil
        }
    }

    /// A podcast or a local file plays after the song: its lyrics no longer apply. Waits a
    /// moment first, in case the player only passes through that item on its way to a song.
    private func closeIfNoSongFollows() {
        guard retryWork == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.retryWork = nil
            if KaraokePlaybackTracker.shared.currentTrackId() == nil {
                self.onNoLyrics()
            } else {
                self.sync()
            }
        }
        retryWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + retryInterval, execute: work)
    }

    private func refreshTimingOffset() {
        guard UserDefaults.lyricsTimingEnabled else {
            timingOffsetMs = 0
            trackTimingOffsetMs = 0
            return
        }
        let offsets = UserDefaults.lyricsTimingOffsets
        timingOffsetMs = offsets.effectiveMs(forTrackId: trackId)
        trackTimingOffsetMs = offsets.perTrackMs(forTrackId: trackId)
    }

    /// Steps this track's own timing correction by `stepMs` (the overlay's buttons use ±100 ms) and persists
    /// it. The correction is clamped to ±10 s; stepping back to zero removes the per-track entry entirely.
    func adjustTimingOffset(by stepMs: Int) {
        guard let trackId, !trackId.isEmpty else { return }

        var offsets = UserDefaults.lyricsTimingOffsets
        let newValue = min(10_000, max(-10_000, offsets.perTrackMs(forTrackId: trackId) + stepMs))
        offsets.setPerTrackMs(newValue, forTrackId: trackId)
        UserDefaults.lyricsTimingOffsets = offsets
        refreshTimingOffset()
        writeDebugLog("[Karaoke] timing offset for \(trackId): track \(newValue) ms, effective \(timingOffsetMs) ms")
    }

    /// Sends the song to a line. False when it cannot.
    func play(from line: KaraokePlaybackPlan.Line) -> Bool {
        guard let trackId, let target = KaraokeLineTouch.seekMs(
            lineStartMs: line.startMs,
            timingOffsetMs: timingOffsetMs,
            songSeconds: PlayerReportedTrack.shared.details(for: trackId)?.durationSeconds
        ) else { return false }
        return KaraokePlaybackTracker.shared.seek(toMs: target, trackId: trackId)
    }

    /// Removes this track's own timing correction (the global one, if any,
    /// still applies).
    func resetTimingOffset() {
        guard let trackId, !trackId.isEmpty else { return }

        var offsets = UserDefaults.lyricsTimingOffsets
        offsets.setPerTrackMs(0, forTrackId: trackId)
        UserDefaults.lyricsTimingOffsets = offsets
        refreshTimingOffset()
    }

    private func fetchMissingLyrics() {
        guard retryWork == nil, let trackId else { return }
        let fetching = isFetchingLyrics(trackId: trackId)
        guard attempts < (fetching ? maxAttemptsWhileFetching : maxAttempts) else {
            writeDebugLog("[Karaoke] no lyrics for \(trackId) after \(attempts) attempts, closing custom lyrics view")
            onNoLyrics()
            return
        }
        attempts += 1
        // The first time also for a cascade job already running: one started ahead of the song gets promoted.
        if !fetching || attempts == 1 {
            writeDebugLog("[Karaoke] track changed to \(trackId) with the custom lyrics view open, fetching lyrics (attempt \(attempts))")
            prefetchLyricsIfNeeded(trackId: trackId)
        }

        let work = DispatchWorkItem { [weak self] in
            self?.retryWork = nil
            self?.sync()
        }
        retryWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + retryInterval, execute: work)
    }
}
