import Foundation

/// How much of the cascade one prefetched track gets (design §4.14):
/// near tracks are fetched in full, far tracks cheaply. `textOnly`
/// and `textAndLine` differ in intent — the far band of the aggressive
/// preset asks only for a lyrics-presence probe — but the source APIs
/// return text and line timing together, so the fetchable difference
/// is the source count and whether the word-sync (karaoke) harvest is
/// taken. Word sync is only ever taken at `.full`.
enum CascadePrefetchDepth: Equatable {
    case full
    case textAndLine
    case textOnly

    var includesWordSync: Bool { self == .full }
}

/// The fetch the planner wants running for one upcoming track: which
/// sources (a prefix of the cascade order, minus sources in their
/// prefetch cooldown) at which depth.
struct CascadePrefetchTier: Equatable {
    var sources: [LyricsSource]
    var depth: CascadePrefetchDepth

    /// Whether `self` already covers everything `other` asks for —
    /// used to decide that a track needs no (re)start.
    func covers(_ other: CascadePrefetchTier) -> Bool {
        depthRank >= other.depthRank
            && other.sources.allSatisfy { sources.contains($0) }
    }

    private var depthRank: Int {
        switch depth {
        case .textOnly: return 0
        case .textAndLine: return 1
        case .full: return 2
        }
    }
}

struct CascadePrefetchPlan: Equatable {
    /// Tracks to start (or upgrade), nearest first.
    var starts: [(trackId: String, tier: CascadePrefetchTier)] = []
    /// Tracks whose unfinished prefetch jobs should be cancelled:
    /// they left the window, were passed by a skip, or fell out of the
    /// shrunken skip-mode window. Settled jobs are the caller's to
    /// keep (their results stay in the memo, §4.14 rule 3).
    var cancels: [String] = []
    /// When the plan should be recomputed even without new events
    /// (debounce/jitter due times, skip-mode exit, refill stages,
    /// cooldown expiries).
    var nextWakeAt: Date?

    static func == (lhs: CascadePrefetchPlan, rhs: CascadePrefetchPlan) -> Bool {
        lhs.cancels == rhs.cancels
            && lhs.nextWakeAt == rhs.nextWakeAt
            && lhs.starts.count == rhs.starts.count
            && zip(lhs.starts, rhs.starts).allSatisfy { $0.trackId == $1.trackId && $0.tier == $1.tier }
    }
}

/// The stage-A prefetch brain (design §4.14, decisions U9/U10).
///
/// Stage A has no queue to read: the window is built from what can be
/// observed — the playing track (P1) and Spotify's own lyrics
/// requests for tracks that are not playing (A2). Signalled tracks
/// keep their signal order; the first signalled track is treated as
/// distance 1, the next as distance 2, and so on. When the playing
/// track changes to a signalled one, everything signalled before it
/// has been passed and drops out; when it changes to a track that was
/// never signalled, the old signals are stale (the queue jumped) and
/// the window is rebuilt from fresh signals.
///
/// This type is pure decision logic — no queues, timers, or fetches —
/// so the host tests drive it with scripted events and a fixed clock.
/// The glue (CascadePrefetchCenter) applies the emitted plan to the
/// job core and schedules the wake-ups.
struct CascadePrefetchPlanner {
    // U9 constants.
    static let debounce: TimeInterval = 1.5
    static let maxJitter: TimeInterval = 2
    static let maxConcurrentPrefetchTracks = 2
    static let skipWindow: TimeInterval = 10
    static let skipThreshold = 3
    static let skipQuietPeriod: TimeInterval = 5
    static let refillStageInterval: TimeInterval = 3
    static let cooldownBase: TimeInterval = 300
    static let cooldownMaximum: TimeInterval = 1800

    private(set) var enabled = false
    private(set) var preset: CascadePrefetchPreset = .standard
    private var orderedSources: [LyricsSource] = []

    private(set) var currentTrackId: String?
    /// Signalled upcoming tracks, in signal order (distance = index + 1).
    private(set) var upcoming: [String] = []
    /// The tier last emitted as a start for each track — the
    /// memoization that keeps re-plans and repeated signals from
    /// restarting what already runs (§4.14 rule 4).
    private var startedTiers: [String: CascadePrefetchTier] = [:]
    private var enteredAt: [String: Date] = [:]
    private var jitters: [String: TimeInterval] = [:]
    private var pendingCancels: [String] = []

    private var lastEventAt: Date?
    private var lastChangeAt: Date?
    private var changeTimes: [Date] = []
    private(set) var skipMode = false
    /// When skip mode last ended; refill stages widen from here.
    private var refillBeganAt: Date?

    private var cooldownUntil: [LyricsSource: Date] = [:]
    private var cooldownLevel: [LyricsSource: Int] = [:]

    private let jitterProvider: (String) -> TimeInterval

    init(jitterProvider: @escaping (String) -> TimeInterval = { _ in 0 }) {
        self.jitterProvider = jitterProvider
    }

    // MARK: - Configuration

    /// Applies the current settings. Changing the preset or the
    /// source order re-derives every tier; the settings-change
    /// invalidation (§4.11) clears the jobs themselves, so the
    /// planner simply forgets what it started and re-plans.
    mutating func configure(enabled: Bool, preset: CascadePrefetchPreset,
                            orderedSources: [LyricsSource]) {
        let changed = self.enabled != enabled
            || self.preset != preset
            || self.orderedSources != orderedSources
        self.enabled = enabled
        self.preset = preset
        self.orderedSources = orderedSources
        if changed {
            if !isActive {
                for trackId in upcoming where !pendingCancels.contains(trackId) {
                    pendingCancels.append(trackId)
                }
                upcoming = []
                enteredAt = [:]
                jitters = [:]
                startedTiers = [:]
            } else {
                // Trim against the *new* window first, while the
                // started tiers are still known, so dropped tracks
                // produce their cancellations; only then forget the
                // tiers, so surviving tracks are re-planned under
                // the new configuration.
                trimToWindow()
                startedTiers = [:]
            }
        }
    }

    /// Prefetch runs only with the cascade on and a preset other
    /// than `.off` (§4.14: with the cascade off, prefetch is fully
    /// disabled too).
    var isActive: Bool { enabled && preset != .off }

    // MARK: - Events

    /// P1: the player reported a (possibly new) playing track.
    mutating func notePlayingTrack(_ trackId: String, at now: Date) {
        guard !trackId.isEmpty else { return }
        lastEventAt = now
        if currentTrackId == trackId { return }
        let isFirstTrack = currentTrackId == nil
        currentTrackId = trackId

        if let index = upcoming.firstIndex(of: trackId) {
            // Everything signalled before the new current track has
            // been passed (played or skipped over): it leaves the
            // window, and its unfinished jobs are cancelled.
            let passed = Array(upcoming[..<index])
            for passedId in passed { dropUpcoming(passedId, cancel: true) }
            upcoming.removeFirst(index + 1)
            startedTiers[trackId] = nil
            enteredAt[trackId] = nil
            jitters[trackId] = nil
        } else if !isFirstTrack {
            // A jump to a track that was never signalled: the queue
            // changed underneath the old signals, which are stale.
            // Rebuild from fresh signals (§4.14 cancellation rule).
            for staleId in upcoming { dropUpcoming(staleId, cancel: true) }
            upcoming = []
        }

        // Every landing on a different track counts toward the
        // skip burst (pressing play and immediately skipping twice
        // is the same burst as skipping three times).
        lastChangeAt = now
        changeTimes.append(now)
        changeTimes.removeAll { now.timeIntervalSince($0) > Self.skipWindow }
        if changeTimes.count >= Self.skipThreshold && !skipMode {
            skipMode = true
            refillBeganAt = nil
            // Concentrate on the track that is playing now: far
            // prefetch in flight is cancelled (the caller keeps
            // settled results in the memo).
            for (offset, upcomingId) in upcoming.enumerated() where offset + 1 >= 2 {
                if startedTiers[upcomingId] != nil && !pendingCancels.contains(upcomingId) {
                    pendingCancels.append(upcomingId)
                }
                // The refill after skip mode must restart these,
                // so the cancelled tier is forgotten.
                startedTiers[upcomingId] = nil
            }
        }
    }

    /// A2: Spotify asked for the lyrics of a track that is not the
    /// playing one — the stage-A signal that the track is near the
    /// playing one (§3.11/§4.14).
    mutating func noteSignal(_ trackId: String, at now: Date) {
        guard isActive, !trackId.isEmpty, trackId != currentTrackId else { return }
        lastEventAt = now
        guard !upcoming.contains(trackId) else { return }
        upcoming.append(trackId)
        enteredAt[trackId] = now
        jitters[trackId] = min(max(jitterProvider(trackId), 0), Self.maxJitter)
        trimToWindow()
    }

    /// A prefetch fetch for this source was rate-limited (429 /
    /// LyricsRequestLimitError). Only prefetch is throttled — the
    /// playing track's job is never affected (§4.14 rule 5).
    mutating func noteRateLimit(source: LyricsSource, at now: Date) {
        let level = (cooldownLevel[source] ?? 0) + 1
        cooldownLevel[source] = level
        let duration = min(
            Self.cooldownBase * pow(2.0, Double(level - 1)),
            Self.cooldownMaximum
        )
        cooldownUntil[source] = now.addingTimeInterval(duration)
        // Tiers for tracks not yet started are derived live in
        // plan() and pick the cooldown up there; tiers already
        // emitted stand (their jobs are already running or done).
    }

    /// A prefetch fetch for this source succeeded: its backoff
    /// resets, so a later 429 starts from the base cooldown again.
    mutating func noteSourceSucceeded(source: LyricsSource) {
        cooldownLevel[source] = nil
        cooldownUntil[source] = nil
    }

    func prefetchCooldownUntil(for source: LyricsSource) -> Date? {
        cooldownUntil[source]
    }

    // MARK: - Planning

    /// Computes what should change at `now`. `activeTrackIds` are the
    /// prefetch jobs the caller currently has in flight — new starts
    /// are capped so that at most `maxConcurrentPrefetchTracks` are
    /// ever in flight (§4.14 rule 1); upgrades of in-flight tracks do
    /// not consume a slot.
    /// Drains the cancellations accumulated since the last plan
    /// without computing starts — the glue uses this when it must
    /// not start anything (e.g. the app is in the background, §4.14
    /// rule 6) but should still honour cancellations.
    mutating func takePendingCancels() -> [String] {
        defer { pendingCancels = [] }
        return pendingCancels
    }

    mutating func plan(at now: Date, activeTrackIds: Set<String>) -> CascadePrefetchPlan {
        var result = CascadePrefetchPlan()
        result.cancels = takePendingCancels()

        guard isActive else {
            return result
        }

        // Skip mode ends after a quiet period; the refill then widens
        // in stages so the refill itself is not a burst.
        if skipMode, let lastChangeAt,
           now.timeIntervalSince(lastChangeAt) >= Self.skipQuietPeriod {
            skipMode = false
            refillBeganAt = now
            changeTimes = []
        }

        var wakes: [Date] = []
        if skipMode, let lastChangeAt {
            wakes.append(lastChangeAt.addingTimeInterval(Self.skipQuietPeriod))
        }
        let maxDistance = allowedMaxDistance(at: now, wakes: &wakes)

        let debounceDue = lastEventAt?.addingTimeInterval(Self.debounce)
        var activeCount = activeTrackIds.count
        for (offset, trackId) in upcoming.enumerated() {
            let distance = offset + 1
            guard let desired = desiredTier(distance: distance, at: now) else { continue }
            if let started = startedTiers[trackId], started.covers(desired) { continue }
            guard distance <= maxDistance else { continue }

            // Start timing is dispersed (§4.14 rule 2): a debounce
            // after the last event, plus this track's jitter.
            var due = enteredAt[trackId] ?? now
            if let debounceDue { due = max(due, debounceDue) }
            due = due.addingTimeInterval(jitters[trackId] ?? 0)
            if now < due {
                wakes.append(due)
                continue
            }

            // Only a track whose job is in flight right now is an
            // upgrade; restarting a settled job fetches again and
            // consumes a slot like any new start.
            let isUpgrade = activeTrackIds.contains(trackId)
            if !isUpgrade && activeCount >= Self.maxConcurrentPrefetchTracks {
                // No free slot: reconsidered when a job settles (the
                // caller re-plans then), so no wake is needed.
                continue
            }
            if !isUpgrade { activeCount += 1 }
            startedTiers[trackId] = desired
            result.starts.append((trackId: trackId, tier: desired))
        }

        for expiry in cooldownUntil.values where expiry > now {
            wakes.append(expiry)
        }
        result.nextWakeAt = wakes.filter { $0 > now }.min()
        return result
    }

    // MARK: - Tiers

    /// The preset's window size: distances beyond this are retained
    /// in the window but never fetched (they slide in first).
    var windowSize: Int { Self.windowSize(for: preset) }

    static func windowSize(for preset: CascadePrefetchPreset) -> Int {
        switch preset {
        case .off: return 0
        case .modest: return 5
        case .standard: return 10
        case .aggressive: return 20
        }
    }

    /// The (source count, depth) a distance maps to under the
    /// preset, or nil when the distance is inside the window but
    /// beyond the fetched band.
    private func band(distance: Int) -> (count: Int, depth: CascadePrefetchDepth)? {
        switch preset {
        case .off:
            return nil
        case .modest:
            switch distance {
            case 1: return (Int.max, .full)
            case 2...3: return (3, .textAndLine)
            case 4...5: return (1, .textAndLine)
            default: return nil
            }
        case .standard: // Plan A (U9)
            switch distance {
            case 1: return (Int.max, .full)
            case 2...3: return (3, .textAndLine)
            case 4...9: return (1, .textAndLine)
            default: return nil
            }
        case .aggressive:
            switch distance {
            case 1: return (Int.max, .full)
            case 2...3: return (3, .textAndLine)
            case 4...9: return (1, .textAndLine)
            case 10...19: return (1, .textOnly)
            default: return nil
            }
        }
    }

    private func desiredTier(distance: Int, at now: Date) -> CascadePrefetchTier? {
        guard let band = band(distance: distance) else { return nil }
        // A source in its prefetch cooldown drops out, and the band
        // backfills with the next rank — the behavior F3.5's host
        // suite documents as intended ("the top-3 band backfills
        // past the cooled source"). Audit D7-5 questioned it; it is
        // kept deliberately: the band expresses "how many sources
        // this distance is worth", and backfilling does not raise
        // the per-track request count above the band's size.
        let available = orderedSources.filter { source in
            guard let until = cooldownUntil[source] else { return true }
            return now >= until
        }
        let sources = Array(available.prefix(band.count == Int.max ? available.count : band.count))
        guard !sources.isEmpty else { return nil }
        return CascadePrefetchTier(sources: sources, depth: band.depth)
    }

    /// How far starts may reach right now: skip mode shrinks the
    /// effective window to distance 1, and the post-skip refill
    /// widens it stage by stage (§4.14 skip rules).
    private func allowedMaxDistance(at now: Date, wakes: inout [Date]) -> Int {
        if skipMode { return 1 }
        guard let refillBeganAt else { return Int.max }
        let elapsed = now.timeIntervalSince(refillBeganAt)
        let stage = Int(elapsed / Self.refillStageInterval)
        switch stage {
        case 0:
            wakes.append(refillBeganAt.addingTimeInterval(Self.refillStageInterval))
            return 1
        case 1:
            wakes.append(refillBeganAt.addingTimeInterval(2 * Self.refillStageInterval))
            return 3
        default:
            return Int.max
        }
    }

    // MARK: - Window bookkeeping

    private mutating func trimToWindow() {
        while upcoming.count > windowSize {
            let dropped = upcoming.removeLast()
            if startedTiers[dropped] != nil && !pendingCancels.contains(dropped) {
                pendingCancels.append(dropped)
            }
            startedTiers[dropped] = nil
            enteredAt[dropped] = nil
            jitters[dropped] = nil
        }
    }

    private mutating func dropUpcoming(_ trackId: String, cancel: Bool) {
        if cancel && startedTiers[trackId] != nil && !pendingCancels.contains(trackId) {
            pendingCancels.append(trackId)
        }
        startedTiers[trackId] = nil
        enteredAt[trackId] = nil
        jitters[trackId] = nil
    }
}
