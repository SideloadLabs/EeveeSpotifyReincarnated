import Foundation

/// Fetches one cascade source's raw result for a track (design §4.7).
/// The app glue builds this from the existing repositories; the host
/// tests substitute a scripted fake. Throwing means the source
/// produced nothing — the job records it as "no components from this
/// source" and moves on; one source's failure never affects another.
typealias CascadeSourceFetch = (LyricsSource, LyricsSearchQuery) throws -> CascadeCandidate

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
                .liriQo: 15, .petit: 10, .genius: 10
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
        let sources: [LyricsSource]
        let startedAt: Date
        var results: [LyricsSource: CascadeCandidate] = [:]
        var arrivedAt: [LyricsSource: Date] = [:]
        var failures: [LyricsSource: SourceFailure] = [:]
        var pending: Set<LyricsSource>

        init(trackId: String, generation: Int, fingerprint: String,
             sources: [LyricsSource], startedAt: Date) {
            self.trackId = trackId
            self.generation = generation
            self.fingerprint = fingerprint
            self.sources = sources
            self.startedAt = startedAt
            self.pending = Set(sources)
        }
    }

    private let configuration: Configuration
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
    /// different fingerprint replaces the old one. Sources inside a
    /// rate-limit cooldown are recorded as failed without being
    /// started (§4.7). Returns whether a new job was started.
    @discardableResult
    func startJob(trackId: String, query: LyricsSearchQuery,
                  sources: [LyricsSource], fingerprint: String) -> Bool {
        condition.lock()
        if let existing = jobs[trackId], existing.fingerprint == fingerprint {
            condition.unlock()
            return false
        }
        let startedAt = now()
        let job = Job(trackId: trackId, generation: generation,
                      fingerprint: fingerprint, sources: sources,
                      startedAt: startedAt)
        jobs[trackId] = job
        jobOrder.removeAll { $0 == trackId }
        jobOrder.append(trackId)
        while jobOrder.count > configuration.memoCapacity {
            let evicted = jobOrder.removeFirst()
            if evicted != trackId { jobs[evicted] = nil }
        }

        var toFetch: [LyricsSource] = []
        for source in sources {
            if let limitedAt = lastRateLimitAt[source],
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

        // Parallel fetch (§4.6 point 2): the order of `sources` is the
        // adoption order only, never the fetch order.
        for source in toFetch {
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
        return true
    }

    func invalidateAll() {
        condition.lock()
        jobs = [:]
        jobOrder = []
        condition.broadcast()
        condition.unlock()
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
        job.results[source] = candidate
        job.arrivedAt[source] = now()
        job.pending.remove(source)
        condition.broadcast()
        condition.unlock()
        onJobUpdated?(trackId)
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
        job.failures[source] = SourceFailure(
            source: source, reason: String(describing: error),
            isRateLimit: rateLimit, at: at
        )
        job.pending.remove(source)
        if rateLimit { lastRateLimitAt[source] = at }
        condition.broadcast()
        condition.unlock()
        onJobUpdated?(trackId)
    }
}
