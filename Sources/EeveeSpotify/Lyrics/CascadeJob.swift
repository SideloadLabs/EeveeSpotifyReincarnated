import Foundation

/// App-side glue for the cascade job (design §4.6/§4.7): builds the
/// job core's fetcher from the existing repositories, starts jobs from
/// the track-change signal (P1) and the request-first fallbacks
/// (P3/P4), and turns a merge into the delivered payload. Everything
/// here is behind `UserDefaults.lyricsCascade.enabled` — with the
/// cascade off none of it runs and delivery is exactly F1's.
final class CascadeJobCenter {
    static let shared = CascadeJobCenter()

    private let core: CascadeJobCore
    /// Serializes job starts: metadata resolution has side effects
    /// (capture promotion, a possible Web API call) and track changes
    /// must be applied in order.
    private let startQueue = DispatchQueue(label: "com.eevee.cascade.start")
    private let baseLock = NSLock()
    /// The official response per track, remembered at delivery so a
    /// late word-sync arrival can still be merged and supplied to
    /// channel B within the same session (§4.6).
    private var officialBases: [String: CascadeLyrics] = [:]
    private var currentTrackId: String?

    private init() {
        core = CascadeJobCore(
            isRateLimitError: { $0 is LyricsRequestLimitError },
            fetch: { source, query in
                try CascadeJobCenter.fetchCandidate(source: source, query: query)
            }
        )
        core.onJobUpdated = { [weak self] trackId in
            self?.supplyChannelB(trackId: trackId)
        }
    }

    // MARK: - Firing points

    /// P1 (§3.9/§4.6): the player observer reported a new playing
    /// track. The job starts in the background so its results are
    /// ready before the NPV opens; nothing here blocks the observer
    /// or any view.
    func notePlayingTrack(_ trackId: String) {
        guard UserDefaults.lyricsCascade.enabled, !trackId.isEmpty else { return }
        startQueue.async {
            if self.currentTrackId != trackId {
                self.currentTrackId = trackId
                self.core.advanceGeneration()
            }
            self.startJobNow(trackId: trackId)
        }
    }

    /// P3/P4 fallback (§4.6): the NPV opened, or a lyrics request
    /// arrived, before any job started for the track. Asynchronous;
    /// the delivery path starts its job synchronously instead.
    func ensureJob(trackId: String) {
        guard UserDefaults.lyricsCascade.enabled, !trackId.isEmpty else { return }
        startQueue.async { self.startJobNow(trackId: trackId) }
    }

    /// Drops every job and remembered base (§4.11: source and cascade
    /// setting changes invalidate the memo).
    func invalidateAll() {
        core.invalidateAll()
        baseLock.lock()
        officialBases = [:]
        baseLock.unlock()
    }

    // MARK: - Delivery

    /// The official response for a track whose lyrics are complete:
    /// channel A stays the F1 pass-through (the official payload wins
    /// untouched), but the response is remembered as the merge base so
    /// the job can still supply, from below, a word-sync component the
    /// official response lacks (§4.15).
    func noteOfficialResponse(trackId: String, lyrics: Lyrics) {
        rememberBase(
            CascadeLyrics.official(trackId: trackId, lyrics: lyrics, fetchedAt: Date()),
            for: trackId
        )
        ensureJob(trackId: trackId)
    }

    /// The cascade delivery for a lyrics request whose official
    /// response is incomplete or unusable: merge what the job has —
    /// waiting only for the channel-A determination, within the §4.6
    /// hold budget — over the official base. Returns nil when the
    /// merge produced no text at all; the caller then falls back to
    /// the pre-cascade routing (which ends in the official payload or
    /// the existing empty-lyrics answer, so the official part always
    /// displays when there is one).
    func cascadeDeliveryData(path: String, originalLyrics: Lyrics?) -> Data? {
        guard let trackId = extractTrackId(from: path), !trackId.isEmpty else { return nil }
        KaraokePlaybackTracker.shared.updateTrackIdFromLyricsFetch(trackId)
        startQueue.sync { self.startJobNow(trackId: trackId) }

        let base = originalLyrics.map {
            CascadeLyrics.official(trackId: trackId, lyrics: $0, fetchedAt: Date())
        } ?? CascadeLyrics(trackId: trackId)
        rememberBase(base, for: trackId)

        // §4.6 delivery hold: at most 15s from the official response,
        // and never past the job's channel-A deadline (T0 + 20s). If
        // the job finished long ago this returns immediately.
        let now = Date()
        let jobStart = core.jobStartedAt(trackId: trackId) ?? now
        let holdUntil = min(
            now.addingTimeInterval(15),
            jobStart.addingTimeInterval(CascadeJobCore.Configuration.playback.channelADeadline)
        )
        let candidates = core.waitForChannelA(trackId: trackId, base: base, holdUntil: holdUntil)
        let report = CascadeMerger.mergeWithReport(base: base, candidates: candidates)
        logOutcome(trackId: trackId, report: report)

        guard report.lyrics.hasText else { return nil }
        publishChannelB(trackId: trackId, merged: report.lyrics)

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
        guard !core.hasCurrentJob(trackId: trackId, fingerprint: fingerprint) else { return }
        let options = UserDefaults.lyricsCascade
        guard options.enabled else { return }
        let resolved = resolveLyricsSearchQuery(trackId: trackId)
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
        officialBases[trackId] = base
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

    /// A source settled after delivery: if real word sync can now be
    /// adopted over the remembered official base, supply it to the
    /// karaoke view — channel B is live, so this still lands in the
    /// same display session (§4.6). The pseudo line-synced fill is
    /// only published at delivery time, not on every late arrival.
    private func supplyChannelB(trackId: String) {
        guard core.wordSyncWindowIsOpen(trackId: trackId),
              let base = rememberedBase(for: trackId) else { return }
        let report = CascadeMerger.mergeWithReport(
            base: base,
            candidates: core.candidates(trackId: trackId, timelyOnly: false)
        )
        guard report.lyrics.hasWordSync else { return }
        publishChannelB(trackId: trackId, merged: report.lyrics)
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

    /// One source's cascade fetch through its existing repository,
    /// unchanged (§4.7). No Genius fallback here: with the cascade on,
    /// Genius is a list member like any other (U7). Playback side
    /// effects of the single-source path (offline piggyback saving)
    /// are F4's concern and deliberately not replicated.
    private static func fetchCandidate(source: LyricsSource, query: LyricsSearchQuery) throws -> CascadeCandidate {
        // The metadata-requiring sources fail the same way the
        // single-source path fails them: without title/artist there
        // is nothing to search with.
        if source == .genius || source == .lrclib || source == .petit {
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
        case .petit: repository = PetitLyricsRepository()
        case .spicylyrics: repository = SpicyLyricsRepository.shared
        case .notReplaced: throw LyricsError.invalidSource
        }

        // Repositories hand word sync to the karaoke store as a side
        // effect of parsing. Harvest what this fetch set, and only
        // what can be attributed to this source — §4.13 makes a
        // component's credit follow its real provider, so a karaoke
        // payload another parallel fetch set must not be claimed here.
        let mark = KaraokeLyricsStore.shared.mark()
        let dto = try repository.getLyrics(query, options: UserDefaults.lyricsOptions)
        var karaoke: KaraokeLyricsDto?
        if KaraokeLyricsStore.shared.wasSet(trackId: query.spotifyTrackId, since: mark),
           let stored = KaraokeLyricsStore.shared.lyrics(forTrackId: query.spotifyTrackId),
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
        // Spicy Lyrics leaves providerName nil (it identifies itself
        // via providerCode); every other word-sync source names
        // itself with its display name.
        guard let providerName = karaoke.providerName else { return source == .spicylyrics }
        return providerName.caseInsensitiveCompare(source.description) == .orderedSame
    }
}
