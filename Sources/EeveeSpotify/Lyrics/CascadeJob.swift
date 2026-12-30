import Foundation

/// App-side glue for the cascade job (design §4.6/§4.7): builds the job core's fetcher from the existing
/// repositories, starts jobs from the track-change signal (P1) and the request-first fallbacks (P3/P4).
final class CascadeJobCenter {
    static let shared = CascadeJobCenter()

    private let core: CascadeJobCore
    /// Serializes job starts: metadata resolution has side effects (capture promotion, a possible Web API
    /// call) and track changes must be applied in order.
    private let startQueue = DispatchQueue(label: "com.eevee.cascade.start")
    private let baseLock = NSLock()
    /// The official response per track, remembered at delivery so a late word-sync arrival can still be
    /// merged and supplied to channel B within the same session (§4.6).
    private var officialBases: [String: CascadeLyrics] = [:]
    private var officialBaseOrder: [String] = []
    /// Cap on remembered official bases (audit D6): the map used to grow by one entry per track for the whole
    /// session.
    private static let officialBaseCapacity = 32
    private var currentTrackId: String?
    /// The P1 early start's debounce (audit D5): a track skipped within this interval never starts provider
    /// fetches at all.
    private static let playbackStartDebounce: TimeInterval = 1.5
    private var pendingStart: DispatchWorkItem?

    private init() {
        core = CascadeJobCore(
            isRateLimitError: { $0 is LyricsRequestLimitError },
            fetch: { source, query in
                try CascadeJobCenter.fetchCandidate(source: source, query: query)
            }
        )
        core.onJobUpdated = { [weak self] trackId in
            guard let self else { return }
            self.supplyChannelB(trackId: trackId)
            // F3.5: a prefetch job's arrivals reset that source's
            // prefetch backoff (§4.14 rule 5).
            if self.core.jobKind(trackId: trackId) == .prefetch {
                for candidate in self.core.candidates(trackId: trackId, timelyOnly: false) {
                    if let source = Self.lyricsSource(for: candidate.source) {
                        CascadePrefetchCenter.shared.noteSourceSucceeded(source)
                    }
                }
            }
        }
        core.onJobSettled = { trackId in
            CascadePrefetchCenter.shared.noteJobSettled(trackId)
        }
        core.onRateLimit = { source, kind in
            // Only prefetch rate limits feed the planner's doubling backoff; a playback job's rate limit is
            // the shared §4.7 cooldown, already handled inside the core.
            guard kind == .prefetch else { return }
            CascadePrefetchCenter.shared.noteRateLimit(source)
        }
    }

    private static func lyricsSource(for id: LyricsSourceID) -> LyricsSource? {
        switch id {
        case .spotifyOfficial: return nil
        case .genius: return .genius
        case .lrclib: return .lrclib
        case .petit: return .petit
        case .spicylyrics: return .spicylyrics
        case .lrcRed: return .lrcRed
        case .liriQo: return .liriQo
        case .unison: return .unison
        case .amll: return .amll
        case .netease: return .netease
        case .lrcmux: return .lrcmux
        case .kugou: return .kugou
        }
    }

    // MARK: - Firing points

    /// P1 (§3.9/§4.6): the player observer reported a new playing track. The job starts in the background so
    /// its results are ready before the NPV opens; nothing here blocks the observer or any view.
    func notePlayingTrack(_ trackId: String) {
        guard UserDefaults.lyricsCascade.enabled, !trackId.isEmpty else { return }
        startQueue.async {
            if self.currentTrackId != trackId {
                self.currentTrackId = trackId
                self.core.advanceGeneration()
                // Skip-burst discipline (audit D5): the previous track's unfinished playback job is
                // cancelled, and this track's early (P1) start is debounced.
                self.core.cancelInFlightPlaybackJobs(exceptTrackId: trackId)
                self.pendingStart?.cancel()
                let item = DispatchWorkItem { [weak self] in
                    guard let self, self.currentTrackId == trackId else { return }
                    self.startJobNow(trackId: trackId)
                }
                self.pendingStart = item
                self.startQueue.asyncAfter(
                    deadline: .now() + Self.playbackStartDebounce, execute: item)
            } else {
                self.startJobNow(trackId: trackId)
            }
        }
        // F3.5 (§4.14): the same track change drives the prefetch window — it slides, passed tracks drop out,
        // and a skip burst narrows it.
        CascadePrefetchCenter.shared.notePlayingTrack(trackId)
    }

    /// P3/P4 fallback (§4.6): the NPV opened, or a lyrics request arrived, before any job started for the
    /// track. Asynchronous; the delivery path starts its job synchronously instead.
    func ensureJob(trackId: String) {
        guard UserDefaults.lyricsCascade.enabled, !trackId.isEmpty else { return }
        startQueue.async { self.startJobNow(trackId: trackId) }
    }

    /// Whether the track's job still waits for a source.
    func isFetching(trackId: String) -> Bool {
        core.jobKind(trackId: trackId) != nil && !core.isSettled(trackId: trackId)
    }

    /// Drops every job and remembered base (§4.11: source and cascade
    /// setting changes invalidate the memo).
    func invalidateAll() {
        core.invalidateAll()
        baseLock.lock()
        officialBases = [:]
        officialBaseOrder = []
        baseLock.unlock()
        CascadePrefetchCenter.shared.invalidateAll()
    }

    // MARK: - Prefetch (F3.5, §4.14 stage A)

    /// Starts (or tops up) a prefetch job for an upcoming track at the planner's tier. An existing playback
    /// job for the track is left alone — it is a superset of any tier.
    @discardableResult
    func startPrefetchJob(trackId: String, tier: CascadePrefetchTier) -> Bool {
        guard UserDefaults.lyricsCascade.enabled, !trackId.isEmpty else { return false }
        var inFlight = false
        startQueue.sync {
            let fingerprint = UserDefaults.lyricsModeFingerprint
            if core.hasCurrentJob(trackId: trackId, fingerprint: fingerprint) {
                if core.jobKind(trackId: trackId) == .prefetch {
                    let resolved = resolveLyricsSearchQuery(trackId: trackId)
                    core.extendJob(trackId: trackId, query: resolved.query,
                                   sources: tier.sources, fingerprint: fingerprint,
                                   kind: .prefetch)
                    // A tier rising to full depth un-suppresses the word-sync harvest (the caller sets the
                    // track's suppression from the tier before this runs).
                    if tier.depth.includesWordSync {
                        core.refetchMissingKaraoke(trackId: trackId, query: resolved.query,
                                                   fingerprint: fingerprint)
                    }
                }
            } else {
                let resolved = resolveLyricsSearchQuery(trackId: trackId)
                core.startJob(trackId: trackId, query: resolved.query,
                              sources: tier.sources, fingerprint: fingerprint,
                              kind: .prefetch)
            }
            inFlight = core.jobKind(trackId: trackId) == .prefetch
                && !core.isSettled(trackId: trackId)
        }
        return inFlight
    }

    /// Cancels an unfinished prefetch job (§4.14 rule 3). Settled jobs are kept — their results stay in the
    /// memo — and playback jobs are never touched.
    func cancelPrefetchJob(trackId: String) {
        startQueue.async {
            guard self.core.jobKind(trackId: trackId) == .prefetch,
                  !self.core.isSettled(trackId: trackId) else { return }
            self.core.removeJob(trackId: trackId)
            writeDebugLog("[Cascade] prefetch cancelled for \(trackId)")
        }
    }

    // MARK: - Delivery

    /// The official response for a track whose lyrics are complete: channel A stays the F1 pass-through (the
    /// official payload wins untouched).
    func noteOfficialResponse(trackId: String, lyrics: Lyrics) {
        rememberOfficialBase(trackId: trackId, lyrics: lyrics)
        ensureJob(trackId: trackId)
    }

    /// Remembers the official response as a merge base without starting a job — for responses Spotify
    /// requested for a track that is not playing (F3.5): no job starts from the delivery path for those.
    func rememberOfficialBase(trackId: String, lyrics: Lyrics) {
        rememberBase(
            CascadeLyrics.official(trackId: trackId, lyrics: lyrics, fetchedAt: Date()),
            for: trackId
        )
    }

    /// Non-blocking cascade delivery for a lyrics request that is not for the playing track (F3.5, §4.14 A2):
    /// merge whatever the (prefetch) job already holds.
    func readyCascadeDeliveryData(path: String, originalLyrics: Lyrics?) -> Data? {
        guard let trackId = extractTrackId(from: path), !trackId.isEmpty else { return nil }
        let base = originalLyrics.map {
            CascadeLyrics.official(trackId: trackId, lyrics: $0, fetchedAt: Date())
        } ?? CascadeLyrics(trackId: trackId)
        rememberBase(base, for: trackId)
        let candidates = core.candidates(trackId: trackId, timelyOnly: true)
        guard !candidates.isEmpty else { return nil }
        let report = CascadeMerger.mergeWithReport(base: base, candidates: candidates)
        guard report.lyrics.hasText else { return nil }
        publishChannelB(trackId: trackId, merged: report.lyrics)
        var lyrics = Lyrics.with {
            $0.data = report.lyrics.toLyricsDto()
                .toSpotifyLyricsData(source: report.lyrics.credits.first ?? "")
        }
        applyLyricsColors(&lyrics, originalLyrics: originalLyrics)
        return try? lyrics.serializedData()
    }

    /// The cascade delivery for a lyrics request whose official response is incomplete or unusable: merge
    /// what the job has — waiting only for the channel-A determination, within the §4.6 hold budget.
    func cascadeDeliveryData(path: String, originalLyrics: Lyrics?) -> Data? {
        guard let trackId = extractTrackId(from: path), !trackId.isEmpty else { return nil }
        KaraokePlaybackTracker.shared.updateTrackIdFromLyricsFetch(trackId)
        startQueue.sync { self.startJobNow(trackId: trackId) }

        let base = originalLyrics.map {
            CascadeLyrics.official(trackId: trackId, lyrics: $0, fetchedAt: Date())
        } ?? CascadeLyrics(trackId: trackId)
        rememberBase(base, for: trackId)

        // §4.6 delivery hold: at most 15s from the official response, and never past the job's channel-A
        // deadline (T0 + 20s). If the job finished long ago this returns immediately.
        let now = Date()
        let jobStart = core.jobStartedAt(trackId: trackId) ?? now
        let holdUntil = min(
            now.addingTimeInterval(15),
            jobStart.addingTimeInterval(CascadeJobCore.Configuration.playback.channelADeadline)
        )
        // Audit B-8: a request that arrives when the job has already settled is a fresh delivery, not the one
        // a late source "missed".
        let candidates = core.isSettled(trackId: trackId)
            ? core.candidates(trackId: trackId, timelyOnly: false)
            : core.waitForChannelA(trackId: trackId, base: base, holdUntil: holdUntil)
        let report = CascadeMerger.mergeWithReport(base: base, candidates: candidates)
        logOutcome(trackId: trackId, report: report)

        guard report.lyrics.hasText else { return nil }
        publishChannelB(trackId: trackId, merged: report.lyrics)
        // F4 (§4.10): the delivered result is what offline keeps.
        saveCascadePlaybackLyrics(trackId: trackId, merged: report.lyrics)

        var lyrics = Lyrics.with {
            $0.data = report.lyrics.toLyricsDto()
                .toSpotifyLyricsData(source: report.lyrics.credits.first ?? "")
        }
        applyLyricsColors(&lyrics, originalLyrics: originalLyrics)
        lyricsState = LyricsLoadingState()
        lyricsState.isEmpty = false
        lyricsState.loadedSuccessfully = true
        return try? lyrics.serializedData()
    }

    // MARK: - Job starting (startQueue only)

    private func startJobNow(trackId: String) {
        let fingerprint = UserDefaults.lyricsModeFingerprint
        let options = UserDefaults.lyricsCascade
        guard options.enabled else { return }
        // §4.11: with prefetch active the memo holds the whole window plus the playing track's own job (audit
        // D3: the fixed 16 broke the aggressive window of 20).
        core.updateMemoCapacity(options.prefetchPreset == .off
            ? 8
            : max(16, CascadePrefetchPlanner.windowSize(for: options.prefetchPreset) + 1))
        // A playback job takes the track's word sync in full — any
        // shallow-prefetch suppression for it ends here.
        CascadePrefetchCenter.shared.setWordSyncSuppressed(false, forTrack: trackId)
        let resolved = resolveLyricsSearchQuery(trackId: trackId)
        if core.hasCurrentJob(trackId: trackId, fingerprint: fingerprint) {
            // A prefetch job may already hold part of this track (§4.14): promote it — only the missing
            // sources start, what already arrived is reused as-is.
            if core.jobKind(trackId: trackId) == .prefetch,
               core.extendJob(trackId: trackId, query: resolved.query,
                              sources: options.sources, fingerprint: fingerprint,
                              kind: .playback) {
                writeDebugLog("[Cascade] prefetch job promoted for \(trackId)")
            }
            // Promotion ends the shallow tiers' word-sync suppression (cleared above), but a source that
            // already delivered a karaoke-less result at a shallow tier is not restarted by the promotion.
            if core.refetchMissingKaraoke(trackId: trackId, query: resolved.query,
                                          fingerprint: fingerprint) {
                writeDebugLog("[Cascade] word-sync re-harvest for \(trackId) on promotion")
            }
            return
        }
        if core.startJob(trackId: trackId, query: resolved.query,
                         sources: options.sources, fingerprint: fingerprint) {
            writeDebugLog(
                "[Cascade] job started for \(trackId) "
                    + "(sources: \(options.sources.map(\.description).joined(separator: ", ")), "
                    + "metadata: \(resolved.metadataStep))"
            )
        }
    }

    // MARK: - Channel B

    private func rememberBase(_ base: CascadeLyrics, for trackId: String) {
        baseLock.lock()
        if officialBases[trackId] == nil {
            officialBaseOrder.append(trackId)
        }
        officialBases[trackId] = base
        while officialBaseOrder.count > Self.officialBaseCapacity {
            officialBases[officialBaseOrder.removeFirst()] = nil
        }
        baseLock.unlock()
    }

    private func rememberedBase(for trackId: String) -> CascadeLyrics? {
        baseLock.lock()
        defer { baseLock.unlock() }
        return officialBases[trackId]
    }

    private func publishChannelB(trackId: String, merged: CascadeLyrics) {
        guard let karaoke = merged.karaokeForChannelB() else { return }
        KaraokeLyricsStore.shared.set(trackId: trackId, lyrics: karaoke)
    }

    /// A source settled after delivery: if real word sync can now be adopted over the remembered official
    /// base, supply it to the karaoke view — channel B is live.
    private func supplyChannelB(trackId: String) {
        guard core.wordSyncWindowIsOpen(trackId: trackId),
              let base = rememberedBase(for: trackId) else { return }
        let candidates = core.candidates(trackId: trackId, timelyOnly: false)
        let report = CascadeMerger.mergeWithReport(base: base, candidates: candidates)
        writeDebugLog("[Cascade] supplyChannelB \(trackId): candidates=" + candidates.map {
            "\($0.source.description)[karaoke=\($0.karaoke?.metadataSummary ?? "none")]"
        }.joined(separator: " ") + " adoptedWordSync=\(report.lyrics.hasWordSync)")
        for decision in report.decisions where decision.component == .wordSync {
            writeDebugLog("[Cascade] supplyChannelB \(trackId): wordSync \(decision.source) -> \(decision.outcome)")
        }
        guard report.lyrics.hasWordSync else {
            // Audit B-8: a line sync that arrived after delivery cannot re-enter channel A (Spotify does not
            // re-ask), but it can still give the karaoke view its line-timing fill when nothing was
            if report.lyrics.hasLineSync,
               KaraokeLyricsStore.shared.lyrics(forTrackId: trackId) == nil {
                publishChannelB(trackId: trackId, merged: report.lyrics)
            }
            return
        }
        publishChannelB(trackId: trackId, merged: report.lyrics)
        // F4 (§4.10): a word sync that landed after delivery upgrades
        // the saved cascade result for this track.
        saveCascadePlaybackLyrics(trackId: trackId, merged: report.lyrics)
    }

    // MARK: - Logging (§4.7: failures are recorded per source/component)

    private func logOutcome(trackId: String, report: CascadeMergeReport) {
        for decision in report.decisions {
            switch decision.outcome {
            case .adopted, .becameBase:
                writeDebugLog("[Cascade] \(trackId): \(decision.component.rawValue) from \(decision.source)")
            case .rejected(let reason):
                writeDebugLog("[Cascade] \(trackId): \(decision.component.rawValue) rejected from \(decision.source): \(reason)")
            case .noComponent, .notNeeded:
                break
            }
        }
        for failure in core.failures(trackId: trackId) {
            writeDebugLog("[Cascade] \(trackId): \(failure.source) failed: \(failure.reason)")
        }
    }

    // MARK: - Fetching

    /// One source's cascade fetch through its existing repository, unchanged (§4.7). No Genius fallback here:
    /// with the cascade on, Genius is a list member like any other (U7).
    private static func fetchCandidate(source: LyricsSource, query: LyricsSearchQuery) throws -> CascadeCandidate {
        // The metadata-requiring sources fail the same way the single-source path fails them: without
        // title/artist there is nothing to search with.
        if source.needsMetadata {
            guard !query.title.isEmpty, !query.primaryArtist.isEmpty else {
                throw LyricsError.noSuchSong
            }
        }

        let repository: LyricsRepository
        switch source {
        case .genius: repository = GeniusLyricsRepository()
        case .lrclib: repository = LrclibLyricsRepository.shared
        case .lrcRed: repository = LrcRedLyricsRepository.shared
        case .liriQo: repository = LiriQoLyricsRepository.shared
        case .unison: repository = UnisonLyricsRepository.shared
        case .amll: repository = AmllLyricsRepository.shared
        case .netease: repository = NeteaseLyricsRepository.shared
        case .lrcmux: repository = LrcmuxLyricsRepository.shared
        case .kugou: repository = KugouLyricsRepository.shared
        case .petit: repository = PetitLyricsRepository()
        case .spicylyrics: repository = SpicyLyricsRepository.shared
        case .notReplaced: throw LyricsError.invalidSource
        }

        // Repositories hand word sync to the karaoke store as a side effect of parsing.
        let mark = KaraokeLyricsStore.shared.mark()
        let dto = try repository.getLyrics(query, options: UserDefaults.lyricsOptions)
        var karaoke: KaraokeLyricsDto?
        if CascadePrefetchCenter.shared.wordSyncAllowed(forTrack: query.spotifyTrackId),
           let stored = KaraokeLyricsStore.shared.lyrics(
               forTrackId: query.spotifyTrackId,
               providerKey: LyricsSourceID(source).description.lowercased(),
               since: mark
           ),
           karaokeBelongsToSource(stored, source: source) {
            karaoke = stored
        }

        return CascadeCandidate(
            source: LyricsSourceID(source),
            fetchedAt: Date(),
            dto: dto,
            karaoke: karaoke
        )
    }

    private static func karaokeBelongsToSource(_ karaoke: KaraokeLyricsDto, source: LyricsSource) -> Bool {
        // Spicy Lyrics leaves providerName nil (it identifies itself via providerCode); every other word-sync
        // source names itself with its display name.
        guard let providerName = karaoke.providerName else { return source == .spicylyrics }
        return providerName.caseInsensitiveCompare(source.description) == .orderedSame
    }
}
