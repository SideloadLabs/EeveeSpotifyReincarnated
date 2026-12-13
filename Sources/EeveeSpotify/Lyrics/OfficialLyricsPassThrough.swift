import Foundation

// F1 (cascade design §4.5 stage A, §4.8): the official lyrics response is
// the base payload, not something to swallow and rebuild. When Spotify's
// own response is complete it is delivered as-is apart from the color
// rewrite; the pre-F1 replacement path (eeveeLyricsData) remains for when
// the official response cannot be used, and for the /download/track/
// plugin path (handled by answerLyricsDownloadAsync before this is
// consulted).

/// Whether Spotify's own response can serve as the delivered lyrics, per
/// the observable part of the design's completeness rule (§4.3): text and
/// line sync, judged through Eevee's minimal schema. Word sync cannot be
/// observed through that schema — it is not judged here, only preserved
/// (see officialPassThroughData). A restriction other than `.unrestricted`
/// counts as unusable: the value-to-display mapping is unconfirmed (§6),
/// and the replacing-source fallback keeps today's behavior for those.
func officialLyricsAreComplete(_ lyrics: Lyrics) -> Bool {
    let data = lyrics.data
    guard data.restriction == .unrestricted else { return false }
    let lines = data.lines
    guard lines.contains(where: { !$0.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else {
        return false
    }
    guard data.timeSynchronized else { return false }
    // Same validity shape as NativeOfflineLyricsFormat.project: offsets
    // non-negative and monotonically non-decreasing, with at least one
    // positive offset on multi-line lyrics. (Eevee's LyricsLine.offsetMs
    // is a plain proto3 scalar, so per-line presence is not observable;
    // this is the strongest check the schema supports.)
    let offsets = lines.map { $0.offsetMs }
    guard offsets.allSatisfy({ $0 >= 0 }),
          zip(offsets, offsets.dropFirst()).allSatisfy({ $0 <= $1 }) else { return false }
    return lines.count <= 1 || offsets.contains { $0 > 0 }
}

/// The official payload with Eevee's color rule applied (§4.8: the shared
/// applyLyricsColors rule, U4 — displayOriginalColors is respected).
///
/// Unknown-field preservation (§4.5 requirement 0): when the official
/// colors stay (displayOriginalColors == true), the original bytes are
/// delivered untouched, so fields outside Eevee's schema (syllables,
/// singColors, anything else) are preserved trivially. When Eevee colors
/// win, the colors submessage alone is spliced into the raw bytes
/// (OfficialPayloadWire): re-serializing the parsed message would
/// rewrite Spotify's syncType field — a varint enum on the wire
/// (2 = syllableSynced) that Eevee's schema types as the Bool
/// `timeSynchronized` — from 2 to 1, degrading word sync to line sync
/// (device report 2026-12-08). The splice leaves every other byte,
/// known or unknown, exactly as Spotify sent it.
func officialPassThroughData(buffer: Data, originalLyrics: Lyrics) -> Data {
    // Untouched only when nothing would change: the original
    // background is shown and no text color is user-picked. With a
    // text pick the colors submessage is spliced as below, so the
    // pick reaches tracks whose official payload this is.
    let colors = UserDefaults.lyricsColors
    if colors.displayOriginalColors, !colors.hasTextColorOverrides {
        return buffer
    }
    var lyrics = originalLyrics
    applyLyricsColors(&lyrics, originalLyrics: originalLyrics)
    if let colorsData = try? lyrics.colors.serializedData() {
        return OfficialPayloadWire.splicingColors(buffer, colorsData: colorsData)
    }
    return (try? lyrics.serializedData()) ?? buffer
}

/// Whether the raw official payload carries word sync (syllables)
/// that Eevee's schema cannot observe. Such a payload must pass
/// through undegraded: the completeness judgment above is blind to
/// syllables, and both rebuild paths — the cascade merge rebuilding
/// channel A and the single-source replacement — rebuild from the
/// component model, which has no official syllables to rebuild
/// from (device report 2026-12-08: "Stand Out Fit In" lost its
/// official word sync to a line-synced rebuild).
func officialPayloadHasSyllables(_ buffer: Data) -> Bool {
    OfficialPayloadWire.hasSyllables(in: buffer)
}

/// Feeds the custom lyrics view from the official payload on the
/// non-cascade pass-through path. With the cascade on, channel B
/// already carries the official lines (line-synced fill, or word
/// sync filled from a lower source); with it off, a complete
/// official response used to reach Spotify's view only, so the
/// custom view stayed empty for exactly the tracks Spotify has
/// lyrics for — and with the official source selected it never
/// opened at all. Official syllables are not observable through
/// Eevee's schema, so this publishes the line-synced fill only;
/// an existing store entry (a provider's word sync) is never
/// overwritten by it.
func publishOfficialKaraokeLyrics(trackId: String?, lyrics: Lyrics) {
    guard let trackId, !trackId.isEmpty,
          UserDefaults.karaokeOptions.enabled,
          UserDefaults.customLyricsViewSourceAllowed,
          KaraokeLyricsStore.shared.lyrics(forTrackId: trackId) == nil else { return }
    let merged = CascadeLyrics.official(trackId: trackId, lyrics: lyrics, fetchedAt: Date())
    guard let karaoke = merged.karaokeForChannelB() else { return }
    KaraokeLyricsStore.shared.set(trackId: trackId, lyrics: karaoke)
    writeDebugLog("[Lyrics] official line-synced fill published to custom lyrics view for \(trackId)")
}

/// Answers a lyrics request Spotify itself answered with an error
/// status — the response shape for tracks with no official lyrics,
/// handled in the delegates' didReceiveResponse. With the cascade
/// off this is the pre-cascade single-source fetch, unchanged. With
/// the cascade on, that fetch bypassed the cascade entirely
/// (device report 2026-12-08: Koruru's "Our Memories" showed no
/// lyrics card with the cascade on, although LRCLIB — a cascade
/// member — has the track line-synced; the selected single source
/// was the only one ever asked). Route it through the same
/// delivery routing as a completed response, with no official
/// payload; nil means "no lyrics anywhere", and the caller lets
/// Spotify's error response through.
func lyricsErrorResponseData(path: String, task: URLSessionTask) -> Data? {
    if UserDefaults.lyricsCascade.enabled {
        let payload = lyricsResponseData(path: path, buffer: Data(), originalLyrics: nil, task: task)
        return payload.isEmpty ? nil : payload
    }
    return try? eeveeLyricsData(path, task: task)
}

/// Delivery routing for a buffered lyrics response (design §4.5):
/// pass-through whenever the official response can be used, replacement
/// only when it cannot. With the notReplaced source there is never a
/// replacement — the official payload is delivered with the color rule
/// applied, which is what makes Eevee's colors work there too (U4).
/// Not called for /download/track/ requests (see the file header).
func lyricsResponseData(path: String, buffer: Data, originalLyrics: Lyrics?, task: URLSessionTask) -> Data {
    // F3 (design §4.6/§4.7): with the cascade on, the job that started
    // at track change completes what the official response lacks. With
    // it off, this function is exactly F1's routing.
    if UserDefaults.lyricsCascade.enabled, let trackId = extractTrackId(from: path) {
        // F3.5 (design §4.14, stage A2): a request for a track the
        // player does not report as playing is Spotify fetching the
        // surroundings of the playing track. That request is the
        // prefetch signal — it starts a tiered prefetch job — and
        // its delivery never waits: whatever the job already holds
        // is merged in, otherwise Spotify's own payload goes back.
        // When the track itself comes up, its own request runs the
        // full §4.6 path below.
        if let playingId = KaraokePlaybackTracker.shared.playerReportedTrackId(),
           playingId != trackId {
            CascadePrefetchCenter.shared.noteLyricsRequestSignal(trackId)
            if let originalLyrics, officialLyricsAreComplete(originalLyrics) {
                CascadeJobCenter.shared.rememberOfficialBase(trackId: trackId, lyrics: originalLyrics)
                return officialPassThroughData(buffer: buffer, originalLyrics: originalLyrics)
            }
            if let originalLyrics, officialPayloadHasSyllables(buffer) {
                // Word sync Eevee's schema cannot see: the payload
                // passes through undegraded even here — a ready
                // merge must not rebuild it into a line-synced one.
                CascadeJobCenter.shared.rememberOfficialBase(trackId: trackId, lyrics: originalLyrics)
                return officialPassThroughData(buffer: buffer, originalLyrics: originalLyrics)
            }
            if let data = CascadeJobCenter.shared.readyCascadeDeliveryData(
                path: path, originalLyrics: originalLyrics
            ) {
                return data
            }
            if let originalLyrics {
                return officialPassThroughData(buffer: buffer, originalLyrics: originalLyrics)
            }
            return buffer
        }
        if let originalLyrics, officialLyricsAreComplete(originalLyrics) {
            // The official payload wins channel A untouched (F1 rule);
            // the cascade only remembers the base so it can supply
            // channel B from below.
            CascadeJobCenter.shared.noteOfficialResponse(trackId: trackId, lyrics: originalLyrics)
            // F4 (§4.10): the delivered result — here the official
            // payload itself — is what offline keeps for this track.
            saveCascadePlaybackLyrics(
                trackId: trackId,
                merged: CascadeLyrics.official(trackId: trackId, lyrics: originalLyrics, fetchedAt: Date()))
            KaraokePlaybackTracker.shared.updateTrackIdFromLyricsFetch(trackId)
            return officialPassThroughData(buffer: buffer, originalLyrics: originalLyrics)
        }
        if let originalLyrics, officialPayloadHasSyllables(buffer) {
            // The official payload carries word sync, so it is never
            // rebuilt from the merge — whatever the completeness
            // judgment said (it cannot see syllables, and may have
            // failed on offset shape alone). It passes through with
            // only the color rule applied; the cascade still
            // remembers the base and can supply channel B from below.
            CascadeJobCenter.shared.noteOfficialResponse(trackId: trackId, lyrics: originalLyrics)
            saveCascadePlaybackLyrics(
                trackId: trackId,
                merged: CascadeLyrics.official(trackId: trackId, lyrics: originalLyrics, fetchedAt: Date()))
            KaraokePlaybackTracker.shared.updateTrackIdFromLyricsFetch(trackId)
            return officialPassThroughData(buffer: buffer, originalLyrics: originalLyrics)
        }
        if let data = CascadeJobCenter.shared.cascadeDeliveryData(path: path, originalLyrics: originalLyrics) {
            return data
        }
        // The cascade produced nothing usable for this track; fall
        // through to the pre-cascade routing below.
    }

    guard let originalLyrics else {
        // Unparseable official payload: only a replacing source has
        // anywhere to go; otherwise deliver Spotify's bytes untouched.
        guard BaseLyricsGroup.isActive else { return buffer }
        return (try? eeveeLyricsData(path, originalLyrics: nil, task: task)) ?? buffer
    }

    let complete = officialLyricsAreComplete(originalLyrics)
    if !BaseLyricsGroup.isActive || complete || officialPayloadHasSyllables(buffer) {
        // Keep the current-track signal the replacement path used to give
        // the karaoke store on every lyrics request.
        if let trackId = extractTrackId(from: path) {
            KaraokePlaybackTracker.shared.updateTrackIdFromLyricsFetch(trackId)
        }
        publishOfficialKaraokeLyrics(trackId: extractTrackId(from: path), lyrics: originalLyrics)
        writeDebugLog("[Lyrics] official pass-through for \(path) (complete=\(complete), source=\(UserDefaults.lyricsSource))")
        return officialPassThroughData(buffer: buffer, originalLyrics: originalLyrics)
    }

    return (try? eeveeLyricsData(path, originalLyrics: originalLyrics, task: task)) ?? buffer
}
