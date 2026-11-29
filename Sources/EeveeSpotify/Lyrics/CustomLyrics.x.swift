import Orion
import SwiftUI
import MediaPlayer

struct BaseLyricsGroup: HookGroup { }

struct LegacyLyricsGroup: HookGroup { }
struct ModernLyricsGroup: HookGroup { }
struct V91LyricsGroup: HookGroup { }            // 9.1.x-safe subset
struct LyricsErrorHandlingGroup: HookGroup { }  // not activated on 9.1.x

var lyricsState = LyricsLoadingState()

// lyricsState is mutated by whichever fetch is running (a prefetch and a
// real fetch can overlap during rapid skipping) and read by the attributes
// UI. All access goes through this lock so the struct is never observed
// half-updated. Concurrent fetches can still replace each other's state,
// but always as a whole — last writer wins.
private let lyricsStateLock = NSLock()

func updateLyricsState(_ update: (inout LyricsLoadingState) -> Void) {
    lyricsStateLock.lock()
    update(&lyricsState)
    lyricsStateLock.unlock()
}

func currentLyricsState() -> LyricsLoadingState {
    lyricsStateLock.lock()
    defer { lyricsStateLock.unlock() }
    return lyricsState
}


private let geniusLyricsRepository = GeniusLyricsRepository()
private let petitLyricsRepository = PetitLyricsRepository()

// Overload for 9.1.6 where we only have track ID from URL
private func loadCustomLyricsForTrackId(_ trackId: String) throws -> Lyrics {

    var source = UserDefaults.lyricsSource

    var currentTitle: String? = nil
    var currentArtist: String? = nil
    var hasMetadata = false

    let needsMetadata = source == .genius || source == .lrclib || source == .petit

    // 1. Use cached metadata if it's for the same track
    if let captured = capturedTrackMetadata(for: trackId) {
        currentTitle = captured.title
        currentArtist = captured.artist
        hasMetadata = true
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
                storeCapturedTrackMetadata(trackId: trackId, title: currentTitle, artist: currentArtist)
            }
        }
    }

    // 3. MPNowPlayingInfoCenter — must be read on the main thread.
    // It always describes the playing track, so it must not be used for another track
    // (Spotify also loads lyrics for tracks that aren't playing yet).
    let nowPlayingIsThisTrack = KaraokePlaybackTracker.shared.playerReportedTrackId().map { $0 == trackId } ?? true
    if !hasMetadata && nowPlayingIsThisTrack {
        var npTitle: String? = nil
        var npArtist: String? = nil
        if Thread.isMainThread {
            npTitle = MPNowPlayingInfoCenter.default().nowPlayingInfo?[MPMediaItemPropertyTitle] as? String
            npArtist = MPNowPlayingInfoCenter.default().nowPlayingInfo?[MPMediaItemPropertyArtist] as? String
        } else {
            DispatchQueue.main.sync {
                npTitle = MPNowPlayingInfoCenter.default().nowPlayingInfo?[MPMediaItemPropertyTitle] as? String
                npArtist = MPNowPlayingInfoCenter.default().nowPlayingInfo?[MPMediaItemPropertyArtist] as? String
            }
        }
        if let title = npTitle, let artist = npArtist, !title.isEmpty, !artist.isEmpty {
            currentTitle = title
            currentArtist = artist
            hasMetadata = true
            storeCapturedTrackMetadata(trackId: trackId, title: title, artist: artist)
        }
    }

    // 4. Spotify Web API fallback using captured Bearer token
    if !hasMetadata, let token = spotifyAccessToken {
        if let info = fetchTrackDetails(trackId: trackId, token: token) {
            currentTitle = info.title
            currentArtist = info.artist
            hasMetadata = true
            storeCapturedTrackMetadata(trackId: trackId, title: currentTitle, artist: currentArtist)
        }
    }

    if needsMetadata && !hasMetadata {
        writeDebugLog("[Lyrics] \(trackId): no title/artist for \(source.description), cannot search")
        throw LyricsError.noSuchSong
    }

    let searchQuery = LyricsSearchQuery(
        title: currentTitle ?? "",
        primaryArtist: currentArtist ?? "",
        spotifyTrackId: trackId
    )
    
    let options = UserDefaults.lyricsOptions
    
    var repository: LyricsRepository

    switch source {
    case .genius:
        repository = geniusLyricsRepository
    case .lrclib:
        repository = LrclibLyricsRepository.shared
    case .petit:
        repository = petitLyricsRepository
    case .spicylyrics:
        repository = SpicyLyricsRepository.shared
    case .notReplaced:
        throw LyricsError.invalidSource
    }
    
    let lyricsDto: LyricsDto
    
    updateLyricsState { $0 = LyricsLoadingState() }

    // The custom lyrics button shows only lyrics this fetch produced; whatever it had
    // stays until the fetch ends, so asking again for the same song never hides it.
    let karaokeMark = KaraokeLyricsStore.shared.mark()
    defer { KaraokeLyricsStore.shared.settle(trackId: searchQuery.spotifyTrackId, since: karaokeMark) }
    
    do {
        lyricsDto = try repository.getLyrics(searchQuery, options: options)
    }
    catch let error {
        if let lyricsError = error as? LyricsError {
            updateLyricsState { $0.fallbackError = lyricsError }
        } else {
            updateLyricsState { $0.fallbackError = .unknownError }
        }
        SelectedProviderFailure.shared.record(trackId: searchQuery.spotifyTrackId, error: currentLyricsState().fallbackError)

        // Attempt Genius fallback if enabled and the primary source isn't already Genius.
        // Genius requires title + artist to search — only attempt if we have them.
        let canFallbackToGenius = source != .genius
            && UserDefaults.lyricsOptions.geniusFallback
            && !(currentTitle ?? "").isEmpty
            && !(currentArtist ?? "").isEmpty
        if canFallbackToGenius {
            source = .genius
            lyricsDto = try geniusLyricsRepository.getLyrics(searchQuery, options: options)
        } else {
            throw error
        }
    }
    
    updateLyricsState {
        $0.isEmpty = lyricsDto.lines.isEmpty
        $0.wasRomanized = lyricsDto.romanization == .romanized
            || (lyricsDto.romanization == .canBeRomanized && UserDefaults.lyricsOptions.romanization)
        $0.loadedSuccessfully = true
    }

    writeDebugLog("[Lyrics] \(trackId): \(source.description), \(lyricsDto.lines.count) lines, synced=\(lyricsDto.timeSynced)")
    publishLineSyncedKaraokeLyrics(lyricsDto, trackId: searchQuery.spotifyTrackId, source: source, since: karaokeMark)
    savePlaybackLyrics(trackId: searchQuery.spotifyTrackId, dto: lyricsDto, source: source)

    let lyrics = Lyrics.with {
        $0.data = lyricsDto.toSpotifyLyricsData(source: source.description)
    }

    return lyrics
}

/// Feeds the custom lyrics view for sources that only have line-level timing.
/// Spicy Lyrics publishes its own (word/syllable) data while parsing, so what it
/// set during this fetch is never overwritten.
private func publishLineSyncedKaraokeLyrics(_ dto: LyricsDto, trackId: String, source: LyricsSource, since mark: Int) {
    guard source.supportsCustomLyricsView, !trackId.isEmpty,
          !KaraokeLyricsStore.shared.wasSet(trackId: trackId, since: mark) else { return }
    guard let karaoke = KaraokeLyricsDto.lineSynced(from: dto, providerName: source.description) else { return }
    KaraokeLyricsStore.shared.set(trackId: trackId, lyrics: karaoke)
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

    let searchQuery = LyricsSearchQuery(
        title: trackTitle,
        primaryArtist: artistName,
        spotifyTrackId: track.trackIdentifier
    )
    
    let options = UserDefaults.lyricsOptions
    var source = UserDefaults.lyricsSource
    
    // switched to swift 5.8 syntax to compile with Theos on Linux.
    var repository: LyricsRepository

    switch source {
    case .genius:
        repository = geniusLyricsRepository
    case .lrclib:
        repository = LrclibLyricsRepository.shared
    case .petit:
        repository = petitLyricsRepository
    case .spicylyrics:
        repository = SpicyLyricsRepository.shared
    case .notReplaced:
        throw LyricsError.invalidSource
    }
    
    let lyricsDto: LyricsDto
    
    updateLyricsState { $0 = LyricsLoadingState() }

    // The custom lyrics button shows only lyrics this fetch produced; whatever it had
    // stays until the fetch ends, so asking again for the same song never hides it.
    let karaokeMark = KaraokeLyricsStore.shared.mark()
    defer { KaraokeLyricsStore.shared.settle(trackId: searchQuery.spotifyTrackId, since: karaokeMark) }
    
    do {
        lyricsDto = try repository.getLyrics(searchQuery, options: options)
    }
    catch let error {
        if let error = error as? LyricsError {
            updateLyricsState { $0.fallbackError = error }
        }
        else {
            updateLyricsState { $0.fallbackError = .unknownError }
        }
        
        if source == .genius || !UserDefaults.lyricsOptions.geniusFallback {
            throw error
        }
        
        source = .genius
        repository = GeniusLyricsRepository()
        
        lyricsDto = try repository.getLyrics(searchQuery, options: options)
    }
    
    updateLyricsState {
        $0.isEmpty = lyricsDto.lines.isEmpty
        $0.wasRomanized = lyricsDto.romanization == .romanized
            || (lyricsDto.romanization == .canBeRomanized && UserDefaults.lyricsOptions.romanization)
        $0.loadedSuccessfully = true
    }

    publishLineSyncedKaraokeLyrics(lyricsDto, trackId: searchQuery.spotifyTrackId, source: source, since: karaokeMark)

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
private var prefetchedResult: PrefetchedLyrics?

// Track ID currently being prefetched, to avoid duplicate background fetches.
private var prefetchingTrackId: String?

// Guards both prefetch variables: the result is produced on a global queue,
// consumed on Spotify's own request threads, and invalidated from the
// settings UI, so every check-and-set sequence below runs under this lock.
private let prefetchStateLock = NSLock()

/// Drops everything remembered from the previous provider. Call when the lyrics
/// source changes so the next visit to any track fetches from the new one.
func invalidateLyricsForSourceChange() {
    prefetchStateLock.lock()
    prefetchedResult = nil
    prefetchingTrackId = nil
    prefetchStateLock.unlock()
    KaraokeLyricsStore.shared.clear()
    writeDebugLog("[Lyrics] provider changed — cleared prefetch and custom lyrics view caches")
}

/// Kicks off a background lyrics fetch for `trackId` so the result is ready
/// before Spotify fires its `/color-lyrics/v2` request.
/// Safe to call multiple times — duplicate calls for the same track are ignored.
func prefetchLyricsIfNeeded(trackId: String) {
    let source = UserDefaults.lyricsSource
    guard source.isReplacingLyrics else { return }
    
    prefetchStateLock.lock()
    // A waiting result from another provider is stale, not "already done".
    if let waiting = prefetchedResult, waiting.source != source { prefetchedResult = nil }
    // Already have a result waiting, or already fetching — nothing to do.
    let shouldFetch = prefetchedResult?.trackId != trackId && prefetchingTrackId != trackId
    if shouldFetch { prefetchingTrackId = trackId }
    prefetchStateLock.unlock()
    
    guard shouldFetch else { return }

    writeDebugLog("[Lyrics] prefetch start for \(trackId)")

    DispatchQueue.global(qos: .userInitiated).async {
        defer {
            prefetchStateLock.lock()
            if prefetchingTrackId == trackId {
                prefetchingTrackId = nil
            }
            prefetchStateLock.unlock()
        }
        do {
            var lyrics = try loadCustomLyricsForTrackId(trackId)

            // Apply color so the prefetched payload is fully valid on its own.
            // Mirrors the logic in getLyricsDataForCurrentTrack; prefetch has no
            // access to Spotify's original lyrics object, so displayOriginalColors
            // can't be honored here — falls back to the static/bg/gray logic.
            let lyricsColorsSettings = UserDefaults.lyricsColors
            if !lyricsColorsSettings.displayOriginalColors {
                let color: Color
                if lyricsColorsSettings.useStaticColor {
                    color = Color(hex: lyricsColorsSettings.staticColor)
                } else if let uiColor = backgroundViewModel?.color() {
                    color = Color(uiColor).normalized(lyricsColorsSettings.normalizationFactor)
                } else {
                    color = Color.gray
                }
                lyrics.colors = LyricsColors.with {
                    $0.backgroundColor = color.uInt32
                    $0.lineColor = Color.black.uInt32
                    $0.activeLineColor = Color.white.uInt32
                }
            }

            // The provider may have been switched while this was in flight.
            guard UserDefaults.lyricsSource == source else {
                writeDebugLog("[Lyrics] prefetch for \(trackId) discarded: provider changed")
                KaraokeLyricsStore.shared.remove(trackId: trackId)
                return
            }

            if let data = try? lyrics.serializedData() {
                prefetchStateLock.lock()
                prefetchedResult = PrefetchedLyrics(trackId: trackId, source: source, data: data)
                prefetchStateLock.unlock()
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
    // Note: if displayOriginalColors is on, the prefetched payload won't carry
    // Spotify's true original colors (prefetch has no access to `originalLyrics`),
    // so it falls back to static/bg/gray coloring in that case — see the caveat
    // in prefetchLyricsIfNeeded.
    prefetchStateLock.lock()
    var consumedPrefetch: PrefetchedLyrics?
    if let prefetched = prefetchedResult, prefetched.trackId == trackIdentifier,
       prefetched.source == UserDefaults.lyricsSource {
        consumedPrefetch = prefetched
        prefetchedResult = nil
    }
    prefetchStateLock.unlock()
    
    if let prefetched = consumedPrefetch {
        writeDebugLog("[Lyrics] using prefetched result for \(trackIdentifier)")
        return prefetched.data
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
    let fallbackTimeout: TimeInterval = 12.0
    let semaphore = DispatchSemaphore(value: 0)
    var fetchedLyrics: Lyrics?
    var fetchedError: Error?
    DispatchQueue.global(qos: .userInitiated).async {
        do {
            fetchedLyrics = try loadCustomLyricsForTrackId(trackIdentifier)
        } catch {
            fetchedError = error
        }
        semaphore.signal()
    }
    guard semaphore.wait(timeout: .now() + fallbackTimeout) == .success else {
        writeDebugLog("[Lyrics] \(trackIdentifier): \(UserDefaults.lyricsSource.description) took longer than \(fallbackTimeout)s — Spotify's own lyrics are used for this song")
        throw LyricsError.noSuchSong
    }
    if let fetchedError = fetchedError {
        writeDebugLog("[Lyrics] \(trackIdentifier): \(UserDefaults.lyricsSource.description) failed: \(fetchedError)")
        throw fetchedError
    }
    guard var lyrics = fetchedLyrics else {
        throw LyricsError.noSuchSong
    }

    applyLyricsColors(&lyrics, originalLyrics: originalLyrics)
    return try lyrics.serializedData()
}

/// The colors Spotify's lyrics view gets with a provider's lyrics. Shared with the saved
/// lyrics that answer a request online (OfflineLyricsSupport), so both look the same.
func applyLyricsColors(_ lyrics: inout Lyrics, originalLyrics: Lyrics?) {
    let lyricsColorsSettings = UserDefaults.lyricsColors
    
    if lyricsColorsSettings.displayOriginalColors, let originalLyrics = originalLyrics {
        lyrics.colors = originalLyrics.colors
    }
    else {
        // no track object on 9.1.6: static color, else background color, else gray
        var color: Color
        
        if lyricsColorsSettings.useStaticColor {
            color = Color(hex: lyricsColorsSettings.staticColor)
        }
        else if let uiColor = backgroundViewModel?.color() {
            color = Color(uiColor)
                .normalized(lyricsColorsSettings.normalizationFactor)
        }
        else {
            color = Color.gray
        }
        
        lyrics.colors = LyricsColors.with {
            $0.backgroundColor = color.uInt32
            $0.lineColor = Color.black.uInt32
            $0.activeLineColor = Color.white.uInt32
        }
    }
}
