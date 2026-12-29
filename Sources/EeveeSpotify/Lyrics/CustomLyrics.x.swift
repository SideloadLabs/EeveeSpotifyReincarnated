import Orion
import SwiftUI
import MediaPlayer

struct BaseLyricsGroup: HookGroup { }

struct LegacyLyricsGroup: HookGroup { }
struct ModernLyricsGroup: HookGroup { }
struct V91LyricsGroup: HookGroup { }            // 9.1.x-safe subset
struct LyricsErrorHandlingGroup: HookGroup { }  // not activated on 9.1.x
struct LyricsAvailabilityGroup: HookGroup { }   // 9.1.x+: has_lyrics forcing only (CustomLyrics+AllTracksLyrics)

private let lyricsStateLock = NSLock()
private var _lyricsState = LyricsLoadingState()
var lyricsState: LyricsLoadingState {
    get { lyricsStateLock.lock(); defer { lyricsStateLock.unlock() }; return _lyricsState }
    set { lyricsStateLock.lock(); defer { lyricsStateLock.unlock() }; _lyricsState = newValue }
}


private let geniusLyricsRepository = GeniusLyricsRepository()
private let petitLyricsRepository = PetitLyricsRepository()

/// The outcome of resolving a track ID into a search query: the query
/// itself, which step supplied the metadata, and what the player
/// observer last reported as the playing track (the fetch log lines
/// record the last two: a title/artist pair is only as trustworthy
/// as the step that supplied it).
struct ResolvedLyricsQuery {
    let query: LyricsSearchQuery
    let metadataStep: String
    let hasMetadata: Bool
    let reportedTrackId: String?
}

/// Title, artist and duration as Spotify shows them on the Lock Screen,
/// read together on the main thread so they describe one song.
private func nowPlayingTrackDetails() -> (title: String?, artist: String?, durationSeconds: Int?) {
    func read() -> (title: String?, artist: String?, durationSeconds: Int?) {
        let info = MPNowPlayingInfoCenter.default().nowPlayingInfo
        return (
            info?[MPMediaItemPropertyTitle] as? String,
            (info?[MPMediaItemPropertyArtist] as? String).map(PlayerReportedTrack.artistWithoutNote),
            PlayerReportedTrack.wholeSeconds((info?[MPMediaItemPropertyPlaybackDuration] as? NSNumber)?.doubleValue)
        )
    }
    return Thread.isMainThread ? read() : DispatchQueue.main.sync(execute: read)
}

/// Resolves title/artist (and duration, when the answering step has
/// it) for a track ID, through the capture / statefulPlayer /
/// player report / now-playing / Web API chain. Shared by the single-source fetch
/// below and the cascade job (F3), which needs the same query for a
/// track whose own lyrics request may not have fired yet.
func resolveLyricsSearchQuery(trackId: String) -> ResolvedLyricsQuery {
    var currentTitle: String? = nil
    var currentArtist: String? = nil
    var currentDurationSeconds: Int? = nil
    var currentIsrc: String? = nil
    var hasMetadata = false
    // Which resolution step produced the metadata, and what the player
    // observer last reported as the playing track. Both are recorded in the
    // success log: a title/artist pair is only as trustworthy as the step
    // that supplied it, and the misattribution fixed below was only visible
    // in hindsight because neither was logged.
    var metadataStep = "none"
    let reportedTrackId = KaraokePlaybackTracker.shared.playerReportedTrackId()

    // 1. Use cached metadata if it's for the same track
    if let captured = capturedTrackMetadata(for: trackId) {
        currentTitle = captured.title
        currentArtist = captured.artist
        currentDurationSeconds = captured.durationSeconds
            ?? PlayerReportedTrack.shared.details(for: trackId)?.durationSeconds
        // The capture's ISRC (Web API step, or learned from a provider
        // response for this track) rides along: it belongs to the same
        // ID-matched resolution as the title/artist pair. The capture
        // is one atomic unit (TrackMetadataCapture), so the ISRC read
        // here was stored *for this track* — never carried over from
        // the previous track's capture, the carry-over that once put
        // the previous track's ISRC on this track's query and had
        // lrc.red serve the previous track's lyrics under this ID.
        currentIsrc = captured.isrc
        hasMetadata = true
        metadataStep = "captured"
    }

    // 2. Try statefulPlayer (most reliable on modern Spotify)
    if !hasMetadata {
        if let player = statefulPlayer,
           let track = player.currentTrack() {
            let currentId = track.URI().spt_trackIdentifier()

            if currentId == trackId {
                currentTitle = track.trackTitle()
                currentArtist = track.artistName()
                hasMetadata = true
                metadataStep = "statefulPlayer"
                // Stored as one unit, without an ISRC: this step
                // cannot supply one, so the slot is cleared — a
                // previous track's ISRC must not survive into this
                // track's capture.
                // The duration comes from the now-playing information, only when it
                // already names this same song.
                if reportedTrackId == trackId {
                    let nowPlaying = nowPlayingTrackDetails()
                    if nowPlaying.title == currentTitle { currentDurationSeconds = nowPlaying.durationSeconds }
                }
                storeCapturedTrackMetadata(
                    trackId: trackId, title: currentTitle, artist: currentArtist, durationSeconds: currentDurationSeconds)
            }
        }
    }

    // 3. What the player itself reported together with this track ID.
    if !hasMetadata, let reported = PlayerReportedTrack.shared.details(for: trackId) {
        currentTitle = reported.title
        currentArtist = reported.artist
        currentDurationSeconds = reported.durationSeconds
        hasMetadata = true
        metadataStep = "player"
        storeCapturedTrackMetadata(
            trackId: trackId, title: reported.title, artist: reported.artist, durationSeconds: reported.durationSeconds)
    }

    // 4. MPNowPlayingInfoCenter — must be read on the main thread.
    // It always describes the playing track, so it must not be used for another track
    // (Spotify also loads lyrics for tracks that aren't playing yet).
    // Adoption therefore requires a *positive* ID match: the player observer
    // must have reported this request's track as the playing one. Treating a
    // missing report (nil) as a match filed the playing track's lyrics under
    // whatever other track ID was being requested (and poisoned the capture
    // with that pairing), so nil is now a non-match and resolution falls
    // through to the ID-keyed Web API step instead.
    let nowPlayingIsThisTrack = reportedTrackId == trackId
    if !hasMetadata && nowPlayingIsThisTrack {
        let nowPlaying = nowPlayingTrackDetails()
        if let title = nowPlaying.title, let artist = nowPlaying.artist, !title.isEmpty, !artist.isEmpty {
            currentTitle = title
            currentArtist = artist
            currentDurationSeconds = nowPlaying.durationSeconds
            hasMetadata = true
            metadataStep = "nowPlaying"
            // Only reached on a confirmed ID match (see the guard above), so
            // this pairing is safe to promote into the capture. Stored
            // as one unit, without an ISRC (this step cannot supply
            // one, so the slot is cleared with the rest).
            storeCapturedTrackMetadata(trackId: trackId, title: title, artist: artist, durationSeconds: nowPlaying.durationSeconds)
        }
    }

    // 5. Spotify Web API fallback using captured Bearer token
    if !hasMetadata, let token = spotifyAccessToken {
        if let info = fetchTrackDetails(trackId: trackId, token: token) {
            currentTitle = info.title
            currentArtist = info.artist
            currentDurationSeconds = info.durationSeconds
            // The response's ISRC used to be parsed and dropped here;
            // it is the one ISRC that is certainly this track's own
            // (the request is keyed by the track ID), so adopt it and
            // keep it in the capture for later resolutions.
            currentIsrc = info.isrc
            hasMetadata = true
            metadataStep = "webAPI"
            // The one store that carries an ISRC: this response is
            // keyed by the track ID, so its ISRC is certainly this
            // track's own, and the capture records it as
            // authoritative (see CapturedIsrcProvenance).
            storeCapturedTrackMetadata(trackId: trackId, title: currentTitle, artist: currentArtist, durationSeconds: info.durationSeconds, isrc: info.isrc)
        }
    }

    return ResolvedLyricsQuery(
        query: LyricsSearchQuery(
            title: currentTitle ?? "",
            primaryArtist: currentArtist ?? "",
            spotifyTrackId: trackId,
            durationSeconds: currentDurationSeconds,
            isrc: currentIsrc
        ),
        metadataStep: metadataStep,
        hasMetadata: hasMetadata,
        reportedTrackId: reportedTrackId
    )
}

// Overload for 9.1.6 where we only have track ID from URL
private func loadCustomLyricsForTrackId(_ trackId: String) throws -> Lyrics {

    var source = UserDefaults.lyricsSource

    let resolved = resolveLyricsSearchQuery(trackId: trackId)
    let searchQuery = resolved.query
    let metadataStep = resolved.metadataStep
    let reportedTrackId = resolved.reportedTrackId

    let needsMetadata = source.needsMetadata

    if needsMetadata && !resolved.hasMetadata {
        writeDebugLog("[Lyrics] \(trackId): no title/artist for \(source.description), cannot search (reportedId=\(reportedTrackId ?? "nil"))")
        throw LyricsError.noSuchSong
    }

    let options = UserDefaults.lyricsOptions
    
    var repository: LyricsRepository

    switch source {
    case .genius:
        repository = geniusLyricsRepository
    case .lrclib:
        repository = LrclibLyricsRepository.shared
    case .lrcRed:
        repository = LrcRedLyricsRepository.shared
    case .liriQo:
        repository = LiriQoLyricsRepository.shared
    case .unison:
        repository = UnisonLyricsRepository.shared
    case .amll:
        repository = AmllLyricsRepository.shared
    case .netease:
        repository = NeteaseLyricsRepository.shared
    case .lrcmux:
        repository = LrcmuxLyricsRepository.shared
    case .kugou:
        repository = KugouLyricsRepository.shared
    case .petit:
        repository = petitLyricsRepository
    case .spicylyrics:
        repository = SpicyLyricsRepository.shared
    case .notReplaced:
        throw LyricsError.invalidSource
    }
    
    let lyricsDto: LyricsDto
    
    lyricsState = LyricsLoadingState()

    // The custom lyrics button shows only lyrics this fetch produced; whatever it had
    // stays until the fetch ends, so asking again for the same song never hides it.
    let karaokeMark = KaraokeLyricsStore.shared.mark()
    defer { KaraokeLyricsStore.shared.settle(trackId: searchQuery.spotifyTrackId, since: karaokeMark) }
    
    do {
        lyricsDto = try repository.getLyrics(searchQuery, options: options)
    }
    catch let error {
        if let lyricsError = error as? LyricsError {
            lyricsState.fallbackError = lyricsError
        } else {
            lyricsState.fallbackError = .unknownError
        }
        SelectedProviderFailure.shared.record(trackId: searchQuery.spotifyTrackId, error: lyricsState.fallbackError)
        writeDebugLog("[Lyrics] \(trackId): \(source.description) itself failed with \(error)")

        // Attempt Genius fallback if enabled and the primary source isn't already Genius.
        // Genius requires title + artist to search — only attempt if we have them.
        let canFallbackToGenius = source != .genius
            && UserDefaults.lyricsOptions.geniusFallback
            && !searchQuery.title.isEmpty
            && !searchQuery.primaryArtist.isEmpty
        if canFallbackToGenius {
            source = .genius
            lyricsDto = try geniusLyricsRepository.getLyrics(searchQuery, options: options)
        } else {
            throw error
        }
    }
    
    lyricsState.isEmpty = lyricsDto.lines.isEmpty
    
    lyricsState.wasRomanized = lyricsDto.romanization == .romanized
        || (lyricsDto.romanization == .canBeRomanized && UserDefaults.lyricsOptions.romanization)
    
    lyricsState.loadedSuccessfully = true

    writeDebugLog("[Lyrics] \(trackId): \(source.description), \(lyricsDto.lines.count) lines, synced=\(lyricsDto.timeSynced), metadata=\(metadataStep), reportedId=\(reportedTrackId ?? "nil")")
    publishFetchedKaraokeLyrics(lyricsDto, trackId: searchQuery.spotifyTrackId, source: source, since: karaokeMark)
    savePlaybackLyrics(trackId: searchQuery.spotifyTrackId, dto: lyricsDto, source: source)

    let lyrics = Lyrics.with {
        $0.data = lyricsDto.toSpotifyLyricsData(source: source.description)
    }

    return lyrics
}

/// Feeds the custom lyrics view with what this fetch produced.
/// A provider's own (word/syllable) data is only *recorded* while
/// parsing now — the store's display slot is written deliberately,
/// never as a parse side effect (audit2 A-1) — so this reads back
/// the record this fetch's provider left and publishes exactly
/// that. Sources that only have line-level timing get the
/// line-synced fill instead, as before; the fill is still never
/// published over a payload this fetch actually produced.
private func publishFetchedKaraokeLyrics(_ dto: LyricsDto, trackId: String, source: LyricsSource, since mark: Int) {
    guard source.supportsCustomLyricsView, !trackId.isEmpty else { return }
    if let parsed = KaraokeLyricsStore.shared.lyrics(
        forTrackId: trackId,
        providerKey: LyricsSourceID(source).description.lowercased(),
        since: mark
    ), karaokeBelongsToFetchedSource(parsed, source: source) {
        KaraokeLyricsStore.shared.set(trackId: trackId, lyrics: parsed)
        return
    }
    guard !KaraokeLyricsStore.shared.wasSet(trackId: trackId, since: mark) else { return }
    guard let karaoke = KaraokeLyricsDto.lineSynced(from: dto, providerName: source.description) else { return }
    KaraokeLyricsStore.shared.set(trackId: trackId, lyrics: karaoke)
}

/// The same attribution check the cascade's harvest applies
/// (CascadeJobCenter): a payload with no provider name is Spicy
/// Lyrics'; any other payload must name the fetching source.
private func karaokeBelongsToFetchedSource(_ karaoke: KaraokeLyricsDto, source: LyricsSource) -> Bool {
    guard let providerName = karaoke.providerName else { return source == .spicylyrics }
    return providerName.caseInsensitiveCompare(source.description) == .orderedSame
}

private func loadCustomLyricsForCurrentTrack() throws -> Lyrics {
    
    guard
        let track = statefulPlayer?.currentTrack() ??
                    nowPlayingScrollViewController?.loadedTrack
        else {
            throw LyricsError.noCurrentTrack
        }
    
    let trackTitle = track.trackTitle()
    let artistName = track.artistName()

    var searchQuery = LyricsSearchQuery(
        title: trackTitle,
        primaryArtist: artistName,
        spotifyTrackId: track.trackIdentifier
    )
    // The player track object carries no ISRC, but the capture may
    // hold one for this track (Web API step, or learned from a
    // provider response); adopt it under the same ID match.
    searchQuery.isrc = capturedTrackIsrc(for: track.trackIdentifier)
    
    let options = UserDefaults.lyricsOptions
    var source = UserDefaults.lyricsSource
    
    // switched to swift 5.8 syntax to compile with Theos on Linux.
    var repository: LyricsRepository

    switch source {
    case .genius:
        repository = geniusLyricsRepository
    case .lrclib:
        repository = LrclibLyricsRepository.shared
    case .lrcRed:
        repository = LrcRedLyricsRepository.shared
    case .liriQo:
        repository = LiriQoLyricsRepository.shared
    case .unison:
        repository = UnisonLyricsRepository.shared
    case .amll:
        repository = AmllLyricsRepository.shared
    case .netease:
        repository = NeteaseLyricsRepository.shared
    case .lrcmux:
        repository = LrcmuxLyricsRepository.shared
    case .kugou:
        repository = KugouLyricsRepository.shared
    case .petit:
        repository = petitLyricsRepository
    case .spicylyrics:
        repository = SpicyLyricsRepository.shared
    case .notReplaced:
        throw LyricsError.invalidSource
    }
    
    let lyricsDto: LyricsDto
    
    lyricsState = LyricsLoadingState()

    // The custom lyrics button shows only lyrics this fetch produced; whatever it had
    // stays until the fetch ends, so asking again for the same song never hides it.
    let karaokeMark = KaraokeLyricsStore.shared.mark()
    defer { KaraokeLyricsStore.shared.settle(trackId: searchQuery.spotifyTrackId, since: karaokeMark) }
    
    do {
        lyricsDto = try repository.getLyrics(searchQuery, options: options)
    }
    catch let error {
        if let error = error as? LyricsError {
            lyricsState.fallbackError = error
        }
        else {
            lyricsState.fallbackError = .unknownError
        }
        
        if source == .genius || !UserDefaults.lyricsOptions.geniusFallback {
            throw error
        }
        
        source = .genius
        repository = GeniusLyricsRepository()
        
        lyricsDto = try repository.getLyrics(searchQuery, options: options)
    }
    
    lyricsState.isEmpty = lyricsDto.lines.isEmpty
    
    lyricsState.wasRomanized = lyricsDto.romanization == .romanized
        || (lyricsDto.romanization == .canBeRomanized && UserDefaults.lyricsOptions.romanization)
    
    lyricsState.loadedSuccessfully = true

    publishFetchedKaraokeLyrics(lyricsDto, trackId: searchQuery.spotifyTrackId, source: source, since: karaokeMark)

    let lyrics = Lyrics.with {
        $0.data = lyricsDto.toSpotifyLyricsData(source: source.description)
    }
    
    return lyrics
}

/// Extracts the Spotify track ID from a `/color-lyrics/v2/track/{trackId}` URL path.
/// Returns nil if the path doesn't match the expected format.
func extractTrackId(from path: String) -> String? {
    guard let range = path.range(of: #"/track/([a-zA-Z0-9]+)"#, options: .regularExpression) else {
        return nil
    }
    let trackId = String(path[range].split(separator: "/").last ?? "")
    return trackId.isEmpty ? nil : trackId
}

// MARK: - Lyrics prefetch
// Holds the result of the most recently completed prefetch. It's consumed (and
// cleared) by the next getLyricsDataForCurrentTrack call for the same track. If
// the real request arrives before prefetch finishes, or is for a different
// track, the prefetch result is simply ignored — this is a best-effort handoff,
// not a general cache.
private struct PrefetchedLyrics {
    let trackId: String
    let source: LyricsSource
    let data: Data
}
private let prefetchLock = NSLock()
private var prefetchedResult: PrefetchedLyrics?

// Track ID currently being prefetched, to avoid duplicate background fetches.
private var prefetchingTrackId: String?

private final class SyncLyricsOutcomeBox {
    private let lock = NSLock()
    private var lyrics: Lyrics?
    private var error: Error?

    func set(lyrics: Lyrics?, error: Error?) {
        lock.lock()
        self.lyrics = lyrics
        self.error = error
        lock.unlock()
    }

    func get() -> (lyrics: Lyrics?, error: Error?) {
        lock.lock()
        defer { lock.unlock() }
        return (lyrics, error)
    }
}

/// Drops everything remembered from the previous provider. Call when the lyrics
/// source changes so the next visit to any track fetches from the new one.
func invalidateLyricsForSourceChange() {
    prefetchLock.lock()
    prefetchedResult = nil
    prefetchingTrackId = nil
    prefetchLock.unlock()
    KaraokeLyricsStore.shared.clear()
    CascadeJobCenter.shared.invalidateAll()
    writeDebugLog("[Lyrics] provider changed — cleared prefetch and custom lyrics view caches")
}

/// Lyrics color settings changed. Colors are resolved at delivery
/// time, so Eevee's own caches mostly need no clearing — the
/// prefetched payload is stored uncolored and re-resolved when
/// delivered, and the cascade memo holds components, not colors.
/// What does hold old colors is the surfaces already on screen
/// (the Glass card/page tint) and the payload Spotify itself
/// cached per track, which Eevee cannot recall. So the visible
/// surfaces are notified to re-tint now. Returning to a track
/// then shows the current card/page backgrounds; its payload
/// text colors update at Spotify's next lyrics request for it.
func invalidateLyricsForColorChange() {
    NotificationCenter.default.post(name: .eeveeLyricsColorsChanged, object: nil)
    writeDebugLog("[Lyrics] color settings changed — visible lyrics surfaces re-tinted")
}

/// Whether a background fetch for `trackId` is still running.
func isFetchingLyrics(trackId: String) -> Bool {
    if UserDefaults.lyricsCascade.enabled {
        return CascadeJobCenter.shared.isFetching(trackId: trackId)
    }
    prefetchLock.lock()
    defer { prefetchLock.unlock() }
    return prefetchingTrackId == trackId
}

/// Kicks off a background lyrics fetch for `trackId` so the result is ready
/// before Spotify fires its `/color-lyrics/v2` request.
/// Safe to call multiple times — duplicate calls for the same track are ignored.
func prefetchLyricsIfNeeded(trackId: String) {
    // With the cascade on, the prefetch signal starts the cascade job
    // instead (F3): the single-source prefetch would fetch the
    // selected source, which cascade mode does not use (U2).
    if UserDefaults.lyricsCascade.enabled {
        CascadeJobCenter.shared.ensureJob(trackId: trackId)
        return
    }

    let source = UserDefaults.lyricsSource
    guard source.isReplacingLyrics else { return }

    prefetchLock.lock()
    if let waiting = prefetchedResult, waiting.source != source { prefetchedResult = nil }
    if prefetchedResult?.trackId == trackId || prefetchingTrackId == trackId {
        prefetchLock.unlock()
        return
    }
    prefetchingTrackId = trackId
    prefetchLock.unlock()

    writeDebugLog("[Lyrics] prefetch start for \(trackId)")

    DispatchQueue.global(qos: .userInitiated).async {
        defer {
            prefetchLock.lock()
            if prefetchingTrackId == trackId {
                prefetchingTrackId = nil
            }
            prefetchLock.unlock()
        }
        do {
            let lyrics = try loadCustomLyricsForTrackId(trackId)

            // No colors are baked in here: the prefetched payload is
            // re-resolved at delivery time (getLyricsDataForCurrentTrack),
            // where Spotify's original lyrics object is available, so the
            // prefetch path resolves exactly like a direct fetch —
            // previously it colored (or didn't) by its own copy of the
            // logic and the two paths could deliver different colors.

            // The provider may have been switched while this was in flight.
            guard UserDefaults.lyricsSource == source else {
                writeDebugLog("[Lyrics] prefetch for \(trackId) discarded: provider changed")
                KaraokeLyricsStore.shared.remove(trackId: trackId)
                return
            }

            if let data = try? lyrics.serializedData() {
                prefetchLock.lock()
                prefetchedResult = PrefetchedLyrics(trackId: trackId, source: source, data: data)
                prefetchLock.unlock()
                writeDebugLog("[Lyrics] prefetch complete for \(trackId)")
            }
        } catch {
            writeDebugLog("[Lyrics] prefetch failed for \(trackId): \(error)")
        }
    }
}

/// Returns a serialized empty `Lyrics` protobuf payload.
/// Used as a fallback when every lyrics source (including Genius fallback) fails,
/// so we show "no lyrics" instead of leaking Spotify's own response.
func emptyLyricsData(originalLyrics: Lyrics? = nil) -> Data? {
    let emptyDto = LyricsDto(lines: [], timeSynced: false, romanization: .original, translation: nil)
    var lyrics = Lyrics.with {
        $0.data = emptyDto.toSpotifyLyricsData(source: "")
    }
    if let originalLyrics = originalLyrics {
        lyrics.colors = originalLyrics.colors
    }
    return try? lyrics.serializedData()
}

func getLyricsDataForCurrentTrack(_ originalPath: String, originalLyrics: Lyrics? = nil) throws -> Data {
    
    // track id from URL path; player objects are nil on 9.1.6
    // path: /color-lyrics/v2/track/{trackId}
    guard let trackIdentifier = extractTrackId(from: originalPath), !trackIdentifier.isEmpty else {
        throw LyricsError.noCurrentTrack
    }

    // The current-track signal until the player observer reports one.
    KaraokePlaybackTracker.shared.updateTrackIdFromLyricsFetch(trackIdentifier)

    clearCapturedTrackMetadata(unlessTrackId: trackIdentifier)

    // Use a prefetched result if one finished in time for this track.
    // The prefetch stored the lyrics uncolored; colors are resolved
    // here, with the original lyrics object at hand, by the same
    // applyLyricsColors a direct fetch goes through — the delivered
    // colors no longer depend on whether the prefetch won the race.
    let currentSource = UserDefaults.lyricsSource
    let prefetchedData: Data? = {
        prefetchLock.lock()
        defer { prefetchLock.unlock() }
        if let prefetched = prefetchedResult, prefetched.trackId == trackIdentifier,
           prefetched.source == currentSource {
            prefetchedResult = nil
            return prefetched.data
        }
        return nil
    }()
    if let prefetchedData {
        writeDebugLog("[Lyrics] using prefetched result for \(trackIdentifier)")
        if var lyrics = try? Lyrics(serializedBytes: prefetchedData) {
            applyLyricsColors(&lyrics, originalLyrics: originalLyrics)
            if let data = try? lyrics.serializedData() { return data }
        }
        return prefetchedData
    }

    // Bounded wait around the synchronous fallback fetch, specifically
    // because a track stuck "queued" (503) on SpicyLyrics has a retry loop
    // (performQuery) that can legitimately run for up to ~26s — and this
    // function runs on whatever thread Spotify itself calls it from, not a
    // background one. Without a bound, skipping through several
    // back-to-back queued tracks could each block that thread for a long
    // stretch, one after another. This is the leading theory for lyrics
    // "breaking" after rapid skipping and needing an app restart to
    // recover — a real, reachable blocking path — though I don't have a
    // direct log capture of that exact failure to confirm the mechanism
    // beyond this.
    //
    // The underlying fetch keeps running in the background past the
    // timeout — its result still reaches KaraokeLyricsStore (and, via
    // whatever the next prefetch/fetch for the same track does,
    // prefetchedResult) through loadCustomLyricsForTrackId itself; only
    // THIS caller stops waiting on it. A slow fetch isn't wasted, it's just
    // no longer something Spotify's own thread sits through.
    //
    // LiriQo answers slowly (its own request budget is 30 s). Giving up on it after 12 s left Spotify with
    // "no lyrics" for the song: the late answer reached the caches, but nothing asked Spotify again, so no lyrics
    // view or custom button showed until the player was touched and the request repeated (then answered at once
    // from the cache). It gets the time its own request is allowed instead.
    let fallbackTimeout: TimeInterval = UserDefaults.lyricsSource == .liriQo ? 35.0 : 12.0
    let semaphore = DispatchSemaphore(value: 0)
    let outcomeBox = SyncLyricsOutcomeBox()
    DispatchQueue.global(qos: .userInitiated).async {
        do {
            outcomeBox.set(lyrics: try loadCustomLyricsForTrackId(trackIdentifier), error: nil)
        } catch {
            outcomeBox.set(lyrics: nil, error: error)
        }
        semaphore.signal()
    }
    guard semaphore.wait(timeout: .now() + fallbackTimeout) == .success else {
        writeDebugLog("[Lyrics] \(trackIdentifier): \(UserDefaults.lyricsSource.description) took longer than \(fallbackTimeout)s — Spotify's own lyrics are used for this song")
        throw LyricsError.noSuchSong
    }
    let outcome = outcomeBox.get()
    if let fetchedError = outcome.error {
        writeDebugLog("[Lyrics] \(trackIdentifier): \(UserDefaults.lyricsSource.description) failed: \(fetchedError)")
        throw fetchedError
    }
    guard var lyrics = outcome.lyrics else {
        throw LyricsError.noSuchSong
    }

    applyLyricsColors(&lyrics, originalLyrics: originalLyrics)
    return try lyrics.serializedData()
}

/// The colors Spotify's lyrics view gets with a provider's lyrics. Shared with the saved
/// lyrics that answer a request online (OfflineLyricsSupport), so both look the same.
/// All deciding happens in LyricsColorResolver — including the readability guarantee
/// for the text colors, which used to be a fixed black/white pair regardless of the
/// background.
func applyLyricsColors(_ lyrics: inout Lyrics, originalLyrics: Lyrics?) {
    let palette = LyricsColorResolver.resolve(
        settings: UserDefaults.lyricsColors,
        original: originalLyrics.map {
            LyricsColorResolver.Palette(
                background: $0.colors.backgroundColor,
                line: $0.colors.lineColor,
                activeLine: $0.colors.activeLineColor)
        }
    )
    lyrics.colors = LyricsColors.with {
        $0.backgroundColor = palette.background
        $0.lineColor = palette.line
        $0.activeLineColor = palette.activeLine
    }
}
