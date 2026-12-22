import Foundation

/// Fetches one cascade source's raw result for a track (design §4.7).
/// The app glue builds this from the existing repositories; the host
/// tests substitute a scripted fake. Throwing means the source
/// produced nothing — the job records it as "no components from this
/// source" and moves on; one source's failure never affects another.
typealias CascadeSourceFetch = (LyricsSource, LyricsSearchQuery) throws -> CascadeCandidate

/// Why a job was started (design §4.14): a `playback` job serves the
/// playing track (its rate limits feed the shared §4.7 cooldown),
/// while a `prefetch` job speculatively fetches an upcoming track —
/// its rate limits are reported to the prefetch planner instead and
/// never throttle the playing track's job (§4.14 rule 5).
enum CascadeJobKind {
    case playback
    case prefetch
}

/// The cascade job's state machine (design §4.6/§4.7/§4.11/§4.12):
/// for one track, fetch every configured source in parallel, keep the
/// per-source raw results in a small memo, and decide — at delivery
/// time — when the channel-A components (text / lineSync) are
/// *determined*: every source ranked above the one a component was
/// adopted from has arrived, failed, or passed its deadline, so
/// waiting longer could not change the merge. Word sync is not part
/// of that determination; it has its own later deadline and reaches
/// the live karaoke view (channel B) when it lands.
///
/// This type knows nothing about repositories, settings, or delivery:
/// the fetch is injected, deadlines are configuration, and all state
/// is keyed by track ID and guarded by a job token + generation, so a
/// result fetched for one track (or by a superseded job for the same
/// track) can never be adopted into another delivery (§4.12).
final class CascadeJobCore {
    struct Configuration {
        /// Per-source adoption deadlines for playback jobs (§4.6):
        /// a result arriving later is kept in the memo (it can still
        /// serve channel B) but does not hold up, or enter, the
        /// channel-A delivery it missed.
        var sourceDeadlines: [LyricsSource: TimeInterval]
        /// Channel-A determination deadline from job start (T0 + 20s).
        var channelADeadline: TimeInterval
        /// Word-sync supply deadline from job start (T0 + 40s).
        var wordSyncDeadline: TimeInterval
        /// How long a rate-limited source is not started again (§4.7).
        var rateLimitCooldown: TimeInterval
        /// Tracks whose job results are kept (§4.11; the
        /// KaraokeLyricsStore capacity is the precedent).
        var memoCapacity: Int

        static let playback = Configuration(
            sourceDeadlines: [
                .spicylyrics: 15, .lrclib: 10, .lrcRed: 15,
                .liriQo: 15, .unison: 12, .amll: 12, .netease: 12, .lrcmux: 15, .kugou: 12, .petit: 10, .genius: 10
            ],
            channelADeadline: 20,
            wordSyncDeadline: 40,
            rateLimitCooldown: 300,
            memoCapacity: 8
        )

        func deadline(for source: LyricsSource) -> TimeInterval {
            sourceDeadlines[source] ?? 10
        }
    }

    struct SourceFailure {
        var source: LyricsSource
        var reason: String
        var isRateLimit: Bool
        var at: Date
    }

    private final class Job {
        let token = UUID()
        let trackId: String
        let generation: Int
        let fingerprint: String
        var kind: CascadeJobKind
        var sources: [LyricsSource]
        let startedAt: Date
        var results: [LyricsSource: CascadeCandidate] = [:]
        var arrivedAt: [LyricsSource: Date] = [:]
        var failures: [LyricsSource: SourceFailure] = [:]
        var pending: Set<LyricsSource>
        /// Sources currently being re-fetched only to harvest the
        /// word sync a shallow prefetch tier skipped (audit B-1).
        /// A harvest retry's failure must not erase the result the
        /// source already delivered — it only hunted for karaoke.
        var harvestRefetch: Set<LyricsSource> = []
        /// Sources whose harvest refetch has already settled in
        /// this job (device log 2026-12-08-1034). The promotion
        /// path runs on every playback state change, so without
        /// this latch each state change restarted a full refetch
        /// round for every source that settled karaoke-less —
        /// the log shows three identical rounds inside 2.5s for
        /// one track. One full-depth harvest per source per job
        /// is definitive: the refetch always runs unsuppressed
        /// (the glue clears the shallow-tier suppression first),
        /// so a source that still has no karaoke after it will
        /// not gain one from an identical retry.
        var harvestCompleted: Set<LyricsSource> = []
        /// Sources whose transient (non-rate-limit) failure has
        /// already been retried once on promotion to playback
        /// (audit A-4). A prefetch-era network blip otherwise
        /// sticks for the job's whole life; the promotion retry
        /// is deliberately once-only so a genuinely broken source
        /// is not hammered on every state change either.
        var promotionRetried: Set<LyricsSource> = []

        init(trackId: String, generation: Int, fingerprint: String,
             kind: CascadeJobKind, sources: [LyricsSource], startedAt: Date) {
            self.trackId = trackId
            self.generation = generation
            self.fingerprint = fingerprint
            self.kind = kind
            self.sources = sources
            self.startedAt = startedAt
            self.pending = Set(sources)
        }
    }

    private var configuration: Configuration
    private let fetch: CascadeSourceFetch
    private let isRateLimitError: (Error) -> Bool
    private let now: () -> Date

    private let condition = NSCondition()
    private var jobs: [String: Job] = [:]
    private var jobOrder: [String] = []
    private var generation = 0
    private var lastRateLimitAt: [LyricsSource: Date] = [:]

    private let fetchQueue = DispatchQueue(
        label: "com.eevee.cascade.fetch", attributes: .concurrent
    )

    /// Called (off the job's lock, on an arbitrary queue) whenever a
    /// source settles — the glue uses it to supply channel B while the
    /// word-sync window is open.
    var onJobUpdated: ((String) -> Void)?

    /// Called when a job's last pending source settles — the prefetch
    /// glue uses it to free a concurrency slot and re-plan (§4.14).
    var onJobSettled: ((String) -> Void)?

    /// Called when a fetch is rate-limited, with the kind of job that
    /// hit it. Prefetch rate limits go to the prefetch planner's own
    /// doubling backoff and never enter the shared cooldown below
    /// (§4.14 rule 5).
    var onRateLimit: ((LyricsSource, CascadeJobKind) -> Void)?

    init(configuration: Configuration = .playback,
         isRateLimitError: @escaping (Error) -> Bool = { _ in false },
         now: @escaping () -> Date = Date.init,
         fetch: @escaping CascadeSourceFetch) {
        self.configuration = configuration
        self.isRateLimitError = isRateLimitError
        self.now = now
        self.fetch = fetch
    }

    // MARK: - Lifecycle

    /// Track changes bump the generation (§4.12). Arrivals are matched
    /// to jobs by token, so a superseded job's late results are dropped
    /// rather than adopted.
    func advanceGeneration() {
        condition.lock()
        generation += 1
        condition.unlock()
    }

    func hasCurrentJob(trackId: String, fingerprint: String) -> Bool {
        condition.lock()
        defer { condition.unlock() }
        return jobs[trackId]?.fingerprint == fingerprint
    }

    /// Starts a job unless an equivalent one (same track, same
    /// configuration fingerprint) already exists — its results are the
    /// memo (§4.11) and are reused, never refetched. A job under a
    /// different fingerprint replaces the old one. For `playback`
    /// jobs, sources inside a rate-limit cooldown are recorded as
    /// failed without being started (§4.7); `prefetch` jobs are not
    /// gated here — the prefetch planner applies its own backoff
    /// before asking (§4.14 rule 5). Returns whether a new job was
    /// started.
    @discardableResult
    func startJob(trackId: String, query: LyricsSearchQuery,
                  sources: [LyricsSource], fingerprint: String,
                  kind: CascadeJobKind = .playback) -> Bool {
        condition.lock()
        if let existing = jobs[trackId], existing.fingerprint == fingerprint {
            condition.unlock()
            return false
        }
        // A replaced job that was still in flight is dropped here;
        // its settle notification must still fire (outside the lock),
        // or the prefetch glue's concurrency slot leaks (audit D2).
        var dropped: [String] = []
        if let replaced = jobs[trackId], !replaced.pending.isEmpty {
            dropped.append(trackId)
        }
        let startedAt = now()
        let job = Job(trackId: trackId, generation: generation,
                      fingerprint: fingerprint, kind: kind, sources: sources,
                      startedAt: startedAt)
        jobs[trackId] = job
        jobOrder.removeAll { $0 == trackId }
        jobOrder.append(trackId)
        dropped += trimMemoLocked(keeping: trackId)

        var toFetch: [LyricsSource] = []
        for source in sources {
            if kind == .playback,
               let limitedAt = lastRateLimitAt[source],
               startedAt.timeIntervalSince(limitedAt) < configuration.rateLimitCooldown {
                job.pending.remove(source)
                job.failures[source] = SourceFailure(
                    source: source, reason: "rate-limit cooldown",
                    isRateLimit: true, at: startedAt
                )
            } else {
                toFetch.append(source)
            }
        }
        let token = job.token
        condition.broadcast()
        condition.unlock()

        for droppedId in dropped { onJobSettled?(droppedId) }
        dispatchFetches(token: token, trackId: trackId, query: query, sources: toFetch)
        return true
    }

    /// Adds the missing sources of `sources` to an existing job —
    /// the promotion path when a prefetched track slides closer
    /// (§4.14: on promotion only what is missing starts; results and
    /// failures already recorded are reused, never refetched). The
    /// exceptions are failures retried on promotion to playback: a
    /// source whose only failure was a *prefetch* rate limit is
    /// tried again, because prefetch backoff must not throttle the
    /// playing track (§4.14 rule 5), and a transient non-rate-limit
    /// failure is retried exactly once (audit A-4 — a prefetch-era
    /// network blip otherwise removes the source from the playing
    /// track's whole session). Passing `kind: .playback` also
    /// promotes the job's kind. Returns whether any source was
    /// (re)started.
    @discardableResult
    func extendJob(trackId: String, query: LyricsSearchQuery,
                   sources: [LyricsSource], fingerprint: String,
                   kind: CascadeJobKind) -> Bool {
        condition.lock()
        guard let job = jobs[trackId], job.fingerprint == fingerprint else {
            condition.unlock()
            return false
        }
        if kind == .playback { job.kind = .playback }
        let startedAt = now()
        var toFetch: [LyricsSource] = []
        for source in sources {
            if job.results[source] != nil || job.pending.contains(source) { continue }
            if let failure = job.failures[source] {
                let rateLimitRetry = failure.isRateLimit && job.kind == .playback
                let promotionRetry = kind == .playback && !job.promotionRetried.contains(source)
                if !rateLimitRetry && !promotionRetry { continue }
                if promotionRetry { job.promotionRetried.insert(source) }
                job.failures[source] = nil
            }
            if job.kind == .playback,
               let limitedAt = lastRateLimitAt[source],
               startedAt.timeIntervalSince(limitedAt) < configuration.rateLimitCooldown {
                job.failures[source] = SourceFailure(
                    source: source, reason: "rate-limit cooldown",
                    isRateLimit: true, at: startedAt
                )
                continue
            }
            if !job.sources.contains(source) { job.sources.append(source) }
            job.pending.insert(source)
            toFetch.append(source)
        }
        // Keep the job's source list in the caller's adoption order.
        job.sources = sources.filter { job.sources.contains($0) }
            + job.sources.filter { !sources.contains($0) }
        let token = job.token
        condition.broadcast()
        condition.unlock()

        dispatchFetches(token: token, trackId: trackId, query: query, sources: toFetch)
        return !toFetch.isEmpty
    }

    /// Re-fetches the sources whose recorded candidate carries no
    /// karaoke, so their word sync can be harvested now that the
    /// track is fetched at full depth (audit B-1). Shallow prefetch
    /// tiers (distance ≥ 2) deliberately skip the word-sync harvest
    /// (§4.14 depth table), but the promotion paths — the tier rising
    /// to `.full`, or the job becoming the playing track's — used to
    /// leave those candidates karaoke-less forever: `extendJob`
    /// never restarts a source that already has a result, so in the
    /// ordinary flow (a track sliding through the window toward the
    /// player) the top sources' word sync never entered the job at
    /// all. Only sources with a result but no karaoke are restarted;
    /// sources still in flight, already holding karaoke, or failed
    /// are untouched. A harvest retry that fails keeps the earlier
    /// result (see `recordFailure`). Each source is harvest-refetched
    /// at most once per job: the promotion path fires on every
    /// playback state change, and a source whose full-depth refetch
    /// settled still karaoke-less must not be restarted by the next
    /// state change (device log 2026-12-08-1034: three identical
    /// refetch rounds inside 2.5s). Returns whether any source was
    /// restarted.
    @discardableResult
    func refetchMissingKaraoke(trackId: String, query: LyricsSearchQuery,
                               fingerprint: String) -> Bool {
        condition.lock()
        guard let job = jobs[trackId], job.fingerprint == fingerprint else {
            condition.unlock()
            return false
        }
        var toFetch: [LyricsSource] = []
        for source in job.sources {
            guard !job.pending.contains(source),
                  !job.harvestCompleted.contains(source),
                  let candidate = job.results[source],
                  candidate.karaoke == nil else { continue }
            job.pending.insert(source)
            job.harvestRefetch.insert(source)
            toFetch.append(source)
        }
        let token = job.token
        condition.unlock()

        dispatchFetches(token: token, trackId: trackId, query: query, sources: toFetch)
        return !toFetch.isEmpty
    }

    /// Drops a job outright — the prefetch cancellation path (§4.14
    /// rule 3). Arrivals already in flight are discarded by the token
    /// check, the honest cancellation the synchronous repositories
    /// allow (§4.12). The caller keeps settled jobs instead, so their
    /// results stay in the memo. A job dropped while still in flight
    /// still reports its settle (audit D2): the prefetch glue counts
    /// its concurrency slots by that notification, and a dropped job
    /// would otherwise hold its slot until the next settings change.
    func removeJob(trackId: String) {
        condition.lock()
        let dropped = jobs[trackId].map { !$0.pending.isEmpty } ?? false
        jobs[trackId] = nil
        jobOrder.removeAll { $0 == trackId }
        condition.broadcast()
        condition.unlock()
        if dropped { onJobSettled?(trackId) }
    }

    /// Drops every in-flight PLAYBACK job except one track's — the
    /// skip-burst discipline (audit D5): when the playing track
    /// changes, the previous track's unfinished playback job can no
    /// longer serve anything (its late word sync would land on a
    /// track nobody is playing), and leaving every skipped track's
    /// job running multiplies provider requests without bound.
    /// Settled jobs are kept — their results are the memo.
    func cancelInFlightPlaybackJobs(exceptTrackId: String) {
        condition.lock()
        var dropped: [String] = []
        for (trackId, job) in jobs
        where trackId != exceptTrackId && job.kind == .playback && !job.pending.isEmpty {
            dropped.append(trackId)
        }
        for trackId in dropped {
            jobs[trackId] = nil
            jobOrder.removeAll { $0 == trackId }
        }
        if !dropped.isEmpty { condition.broadcast() }
        condition.unlock()
        for trackId in dropped { onJobSettled?(trackId) }
    }

    func jobKind(trackId: String) -> CascadeJobKind? {
        condition.lock()
        defer { condition.unlock() }
        return jobs[trackId]?.kind
    }

    /// Whether the track's job has nothing left in flight.
    func isSettled(trackId: String) -> Bool {
        condition.lock()
        defer { condition.unlock() }
        guard let job = jobs[trackId] else { return false }
        return job.pending.isEmpty
    }

    /// §4.11: with prefetch active the memo must hold the whole
    /// window, so its capacity follows the prefetch configuration
    /// (the glue sizes it from the preset's window — audit D3).
    func updateMemoCapacity(_ capacity: Int) {
        condition.lock()
        configuration.memoCapacity = capacity
        let dropped = trimMemoLocked(keeping: nil)
        condition.unlock()
        for trackId in dropped { onJobSettled?(trackId) }
    }

    /// Evicts jobs until the memo fits, returning the track IDs of
    /// in-flight jobs that were dropped (their settle notifications
    /// are the caller's to fire, outside the lock — audit D2).
    /// Eviction prefers work nothing waits for: settled prefetch
    /// jobs first, then settled playback jobs, then in-flight
    /// prefetch, and only last an in-flight playback job (audit D3:
    /// plain FIFO let far prefetch starts evict the playing track's
    /// job and force refetches). Within a class, oldest first. The
    /// kept track is never evicted; a kept track that is also the
    /// oldest no longer drops out of the order while staying in the
    /// memo (audit D7-4).
    private func trimMemoLocked(keeping keptTrackId: String?) -> [String] {
        func evictionClass(_ job: Job) -> Int {
            switch (job.kind, job.pending.isEmpty) {
            case (.prefetch, true): return 0
            case (.playback, true): return 1
            case (.prefetch, false): return 2
            case (.playback, false): return 3
            }
        }
        var dropped: [String] = []
        while jobOrder.count > configuration.memoCapacity {
            var victim: String?
            var victimClass = Int.max
            for trackId in jobOrder where trackId != keptTrackId {
                guard let job = jobs[trackId] else { continue }
                let jobClass = evictionClass(job)
                if jobClass < victimClass {
                    victimClass = jobClass
                    victim = trackId
                }
            }
            guard let evicted = victim else { break }
            jobOrder.removeAll { $0 == evicted }
            if let job = jobs.removeValue(forKey: evicted), !job.pending.isEmpty {
                dropped.append(evicted)
            }
        }
        return dropped
    }

    private func dispatchFetches(token: UUID, trackId: String,
                                 query: LyricsSearchQuery, sources: [LyricsSource]) {
        // Parallel fetch (§4.6 point 2): the order of `sources` is the
        // adoption order only, never the fetch order.
        for source in sources {
            fetchQueue.async {
                do {
                    let candidate = try self.fetch(source, query)
                    self.recordArrival(token: token, trackId: trackId,
                                       source: source, candidate: candidate)
                } catch {
                    self.recordFailure(token: token, trackId: trackId,
                                       source: source, error: error)
                }
            }
        }
    }

    func invalidateAll() {
        condition.lock()
        let dropped = jobs.values.filter { !$0.pending.isEmpty }.map(\.trackId)
        jobs = [:]
        jobOrder = []
        condition.broadcast()
        condition.unlock()
        for trackId in dropped { onJobSettled?(trackId) }
    }

    // MARK: - Inspection

    func jobStartedAt(trackId: String) -> Date? {
        condition.lock()
        defer { condition.unlock() }
        return jobs[trackId]?.startedAt
    }

    func failures(trackId: String) -> [SourceFailure] {
        condition.lock()
        defer { condition.unlock() }
        guard let job = jobs[trackId] else { return [] }
        return job.sources.compactMap { job.failures[$0] }
    }

    /// Arrived results in adoption order. With `timelyOnly`, results
    /// that arrived past their source deadline (or past the channel-A
    /// deadline) are excluded — they stay in the memo for channel B
    /// and later reuse, but never enter a channel-A delivery (§4.7).
    func candidates(trackId: String, timelyOnly: Bool) -> [CascadeCandidate] {
        condition.lock()
        defer { condition.unlock() }
        guard let job = jobs[trackId] else { return [] }
        return candidatesLocked(job, timelyOnly: timelyOnly)
    }

    /// Whether late word sync may still be supplied to channel B for
    /// this track (T0 + wordSyncDeadline, §4.6).
    func wordSyncWindowIsOpen(trackId: String) -> Bool {
        condition.lock()
        defer { condition.unlock() }
        guard let job = jobs[trackId] else { return false }
        return now() <= job.startedAt.addingTimeInterval(configuration.wordSyncDeadline)
    }

    // MARK: - Delivery determination

    /// Blocks the calling thread (a delivery thread — never the main
    /// thread, §4.12) until the channel-A components are determined
    /// or `holdUntil` passes, then returns the timely candidates in
    /// adoption order for merging. The hold is bounded by the job's
    /// channel-A deadline as well (§4.6: the delivery hold is at most
    /// 15s from the official response and never past T0 + 20s).
    func waitForChannelA(trackId: String, base: CascadeLyrics, holdUntil: Date) -> [CascadeCandidate] {
        condition.lock()
        defer { condition.unlock() }
        guard let job = jobs[trackId] else { return [] }
        while !channelADetermined(job, base: base, at: now()) {
            let limit = min(holdUntil, job.startedAt.addingTimeInterval(configuration.channelADeadline))
            let remaining = limit.timeIntervalSince(now())
            if remaining <= 0 { break }
            // Poll as well as broadcast: a source silently passing its
            // deadline also settles the determination.
            _ = condition.wait(until: Date().addingTimeInterval(min(remaining, 0.25)))
        }
        return candidatesLocked(job, timelyOnly: true)
    }

    // MARK: - Internals (condition held unless noted)

    private func candidatesLocked(_ job: Job, timelyOnly: Bool) -> [CascadeCandidate] {
        job.sources.compactMap { source in
            guard let candidate = job.results[source],
                  let arrivedAt = job.arrivedAt[source] else { return nil }
            if timelyOnly {
                let limit = job.startedAt.addingTimeInterval(
                    min(configuration.deadline(for: source), configuration.channelADeadline)
                )
                guard arrivedAt <= limit else { return nil }
            }
            return candidate
        }
    }

    /// A source is closed for determination when it has arrived,
    /// failed, or passed the earlier of its own deadline and the
    /// channel-A deadline — after that, its (timely) contribution can
    /// no longer change.
    private func isClosed(_ job: Job, source: LyricsSource, at now: Date) -> Bool {
        if job.results[source] != nil || job.failures[source] != nil { return true }
        let limit = job.startedAt.addingTimeInterval(
            min(configuration.deadline(for: source), configuration.channelADeadline)
        )
        return now >= limit
    }

    /// §4.7: a component's adoption is final when every source ranked
    /// above the adopting source is closed (or, with no adopter yet,
    /// when every source is closed) — or when the job deadline passes.
    private func channelADetermined(_ job: Job, base: CascadeLyrics, at now: Date) -> Bool {
        if now >= job.startedAt.addingTimeInterval(configuration.channelADeadline) {
            return true
        }
        let report = CascadeMerger.mergeWithReport(
            base: base, candidates: candidatesLocked(job, timelyOnly: true)
        )
        for component in [LyricsComponentKind.text, .lineSync] {
            if component == .text && base.hasText { continue }
            if component == .lineSync && base.hasLineSync { continue }
            let adopter = report.decisions.first {
                $0.component == component
                    && ($0.outcome == .adopted || $0.outcome == .becameBase)
            }?.source
            let adopterIndex = adopter.flatMap { adopted in
                job.sources.firstIndex { LyricsSourceID($0) == adopted }
            }
            let threshold = adopterIndex ?? job.sources.count
            for (index, source) in job.sources.enumerated() where index < threshold {
                if !isClosed(job, source: source, at: now) { return false }
            }
        }
        return true
    }

    private func recordArrival(token: UUID, trackId: String,
                               source: LyricsSource, candidate: CascadeCandidate) {
        condition.lock()
        guard let job = jobs[trackId], job.token == token else {
            condition.unlock()
            return
        }
        // A harvest-refetch arrival (audit B-1) contributes its
        // karaoke only (audit A-6): the first fetch's dto stands.
        // The refetch re-asks the provider, which may answer with a
        // different record selection than the first fetch; letting
        // that answer replace the whole candidate could silently
        // DROP a component the first fetch had already delivered
        // (a failure keeps the earlier result — a degraded success
        // must not do worse). The harvest exists to fill the
        // karaoke slot, so that is the only slot it may change.
        if job.harvestRefetch.contains(source), let existing = job.results[source] {
            job.results[source] = CascadeCandidate(
                source: existing.source,
                fetchedAt: existing.fetchedAt,
                dto: existing.dto,
                karaoke: candidate.karaoke ?? existing.karaoke
            )
        } else {
            job.results[source] = candidate
        }
        // Timeliness is keyed to the source's FIRST arrival: a
        // word-sync harvest retry (audit B-1) replaces the candidate
        // but must not push a source that arrived in time out of the
        // channel-A candidate set by re-stamping its arrival.
        if job.arrivedAt[source] == nil { job.arrivedAt[source] = now() }
        if job.harvestRefetch.remove(source) != nil {
            job.harvestCompleted.insert(source)
        }
        job.pending.remove(source)
        let settled = job.pending.isEmpty
        condition.broadcast()
        condition.unlock()
        onJobUpdated?(trackId)
        if settled { onJobSettled?(trackId) }
    }

    private func recordFailure(token: UUID, trackId: String,
                               source: LyricsSource, error: Error) {
        let rateLimit = isRateLimitError(error)
        condition.lock()
        guard let job = jobs[trackId], job.token == token else {
            condition.unlock()
            return
        }
        let at = now()
        // A settled harvest refetch latches the source for this
        // job, on failure as on arrival (see harvestCompleted).
        let wasHarvestRefetch = job.harvestRefetch.remove(source) != nil
        if wasHarvestRefetch { job.harvestCompleted.insert(source) }
        // A word-sync harvest retry (audit B-1) that fails leaves the
        // source's earlier result — and its clean record — untouched:
        // the retry only hunted for karaoke the first fetch skipped,
        // and a transient error while hunting is not a fetch failure.
        if wasHarvestRefetch, job.results[source] != nil {
            job.pending.remove(source)
            let settled = job.pending.isEmpty
            condition.broadcast()
            condition.unlock()
            onJobUpdated?(trackId)
            if settled { onJobSettled?(trackId) }
            return
        }
        job.failures[source] = SourceFailure(
            source: source, reason: String(describing: error),
            isRateLimit: rateLimit, at: at
        )
        job.pending.remove(source)
        // Only a playback job's rate limit enters the shared §4.7
        // cooldown; a prefetch job's is the planner's own backoff
        // and must not throttle the playing track (§4.14 rule 5).
        if rateLimit && job.kind == .playback { lastRateLimitAt[source] = at }
        let settled = job.pending.isEmpty
        let kind = job.kind
        condition.broadcast()
        condition.unlock()
        if rateLimit { onRateLimit?(source, kind) }
        onJobUpdated?(trackId)
        if settled { onJobSettled?(trackId) }
    }
}
