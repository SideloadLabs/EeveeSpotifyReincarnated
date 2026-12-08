import Orion
import SwiftUI
import MediaPlayer

struct BaseLyricsGroup: HookGroup { }

struct LegacyLyricsGroup: HookGroup { }
struct ModernLyricsGroup: HookGroup { }
struct V91LyricsGroup: HookGroup { }            // 9.1.x-safe subset
struct LyricsErrorHandlingGroup: HookGroup { }  // not activated on 9.1.x
struct LyricsAvailabilityGroup: HookGroup { }   // 9.1.x+: has_lyrics forcing only (CustomLyrics+AllTracksLyrics)

var lyricsState = LyricsLoadingState()


private let geniusLyricsRepository = GeniusLyricsRepository()
private let petitLyricsRepository = PetitLyricsRepository()

// Overload for 9.1.6 where we only have track ID from URL
private func loadCustomLyricsForTrackId(_ trackId: String) throws -> Lyrics {

    var source = UserDefaults.lyricsSource

    var currentTitle: String? = nil
    var currentArtist: String? = nil
    var currentDurationSeconds: Int? = nil
    var hasMetadata = false
    // Which resolution step produced the metadata, and what the player
    // observer last reported as the playing track. Both are recorded in the
    // success log: a title/artist pair is only as trustworthy as the step
    // that supplied it, and the misattribution fixed below was only visible
    // in hindsight because neither was logged.
    var metadataStep = "none"
    let reportedTrackId = KaraokePlaybackTracker.shared.playerReportedTrackId()

    let needsMetadata = source == .genius || source == .lrclib || source == .petit

    // 1. Use cached metadata if it's for the same track
    if capturedTrackId == trackId, let title = capturedTrackTitle, let artist = capturedArtistName {
        currentTitle = title
        currentArtist = artist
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
                capturedTrackId = trackId
                capturedTrackTitle = currentTitle
                capturedArtistName = currentArtist
            }
        }
    }

    // 3. MPNowPlayingInfoCenter — must be read on the main thread.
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
            metadataStep = "nowPlaying"
            // Only reached on a confirmed ID match (see the guard above), so
            // this pairing is safe to promote into the capture.
            capturedTrackId = trackId
            capturedTrackTitle = title
            capturedArtistName = artist
        }
    }

    // 4. Spotify Web API fallback using captured Bearer token
    if !hasMetadata, let token = spotifyAccessToken {
        if let info = fetchTrackDetails(trackId: trackId, token: token) {
            currentTitle = info.title
            currentArtist = info.artist
            currentDurationSeconds = info.durationSeconds
            hasMetadata = true
            metadataStep = "webAPI"
            capturedTrackId = trackId
            capturedTrackTitle = currentTitle
            capturedArtistName = currentArtist
        }
    }

    if needsMetadata && !hasMetadata {
        writeDebugLog("[Lyrics] \(trackId): no title/artist for \(source.description), cannot search (reportedId=\(reportedTrackId ?? "nil"))")
        throw LyricsError.noSuchSong
    }

    let searchQuery = LyricsSearchQuery(
        title: currentTitle ?? "",
        primaryArtist: currentArtist ?? "",
        spotifyTrackId: trackId,
        durationSeconds: currentDurationSeconds
    )
    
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
    
    lyricsState.isEmpty = lyricsDto.lines.isEmpty
    
    lyricsState.wasRomanized = lyricsDto.romanization == .romanized
        || (lyricsDto.romanization == .canBeRomanized && UserDefaults.lyricsOptions.romanization)
    
    lyricsState.loadedSuccessfully = true

    writeDebugLog("[Lyrics] \(trackId): \(source.description), \(lyricsDto.lines.count) lines, synced=\(lyricsDto.timeSynced), metadata=\(metadataStep), reportedId=\(reportedTrackId ?? "nil")")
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
    case .lrcRed:
        repository = LrcRedLyricsRepository.shared
    case .liriQo:
        repository = LiriQoLyricsRepository.shared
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

/// Drops everything remembered from the previous provider. Call when the lyrics
/// source changes so the next visit to any track fetches from the new one.
func invalidateLyricsForSourceChange() {
    prefetchedResult = nil
    prefetchingTrackId = nil
    KaraokeLyricsStore.shared.clear()
    writeDebugLog("[Lyrics] provider changed — cleared prefetch and custom lyrics view caches")
}

/// Kicks off a background lyrics fetch for `trackId` so the result is ready
/// before Spotify fires its `/color-lyrics/v2` request.
/// Safe to call multiple times — duplicate calls for the same track are ignored.
func prefetchLyricsIfNeeded(trackId: String) {
    let source = UserDefaults.lyricsSource
    guard source.isReplacingLyrics else { return }
    // A waiting result from another provider is stale, not "already done".
    if let waiting = prefetchedResult, waiting.source != source { prefetchedResult = nil }
    // Already have a result waiting, or already fetching — nothing to do.
    if prefetchedResult?.trackId == trackId { return }
    if prefetchingTrackId == trackId { return }

    prefetchingTrackId = trackId
    writeDebugLog("[Lyrics] prefetch start for \(trackId)")

    DispatchQueue.global(qos: .userInitiated).async {
        defer {
            if prefetchingTrackId == trackId {
                prefetchingTrackId = nil
            }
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
                prefetchedResult = PrefetchedLyrics(trackId: trackId, source: source, data: data)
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

    if capturedTrackId != trackIdentifier {
        capturedTrackTitle = nil
        capturedArtistName = nil
        capturedTrackId = nil
    }

    // Use a prefetched result if one finished in time for this track.
    // The prefetch stored the lyrics uncolored; colors are resolved
    // here, with the original lyrics object at hand, by the same
    // applyLyricsColors a direct fetch goes through — the delivered
    // colors no longer depend on whether the prefetch won the race.
    if let prefetched = prefetchedResult, prefetched.trackId == trackIdentifier,
       prefetched.source == UserDefaults.lyricsSource {
        prefetchedResult = nil
        writeDebugLog("[Lyrics] using prefetched result for \(trackIdentifier)")
        if var lyrics = try? Lyrics(serializedBytes: prefetched.data) {
            applyLyricsColors(&lyrics, originalLyrics: originalLyrics)
            if let data = try? lyrics.serializedData() { return data }
        }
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
    //
    // LiriQo answers slowly (its own request budget is 30 s). Giving up on it after 12 s left Spotify with
    // "no lyrics" for the song: the late answer reached the caches, but nothing asked Spotify again, so no lyrics
    // view or custom button showed until the player was touched and the request repeated (then answered at once
    // from the cache). It gets the time its own request is allowed instead.
    let fallbackTimeout: TimeInterval = UserDefaults.lyricsSource == .liriQo ? 35.0 : 12.0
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

/// The appearance accent color as the resolver consumes it. Read
/// from the stored value at delivery time, not from Theme's launch
/// snapshot: the color-swap machinery works on the snapshot (the
/// appearance settings themselves ask for a relaunch there), but
/// lyrics colors are resolved per delivery, so an accent change
/// reaches the next lyrics answer without one.
func lyricsAccentColor() -> UInt32 {
    LyricsColorResolver.accentARGB(storedRGB: UserDefaults.accentRGB)
}

/// The colors Spotify's lyrics view gets with a provider's lyrics. Shared with the saved
/// lyrics that answer a request online (OfflineLyricsSupport), so both look the same.
/// All deciding happens in LyricsColorResolver — including the readability guarantee
/// for the text colors, which used to be a fixed black/white pair regardless of the
/// background (unreadable on the dark backgrounds the player color produces).
func applyLyricsColors(_ lyrics: inout Lyrics, originalLyrics: Lyrics?) {
    let playerBackground: UInt32?
    if let uiColor = backgroundViewModel?.color() {
        playerBackground = Color(uiColor).uInt32
    }
    else {
        playerBackground = nil
    }
    let palette = LyricsColorResolver.resolve(
        settings: UserDefaults.lyricsColors,
        original: originalLyrics.map {
            LyricsColorResolver.Palette(
                background: $0.colors.backgroundColor,
                line: $0.colors.lineColor,
                activeLine: $0.colors.activeLineColor)
        },
        playerBackground: playerBackground,
        accent: lyricsAccentColor()
    )
    lyrics.colors = LyricsColors.with {
        $0.backgroundColor = palette.background
        $0.lineColor = palette.line
        $0.activeLineColor = palette.activeLine
    }
}
