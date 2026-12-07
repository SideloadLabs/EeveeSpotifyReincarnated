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
/// win, the parsed message is re-serialized; every generated message in
/// Lyrics.pb.swift carries its unknownFields through traverse, so
/// out-of-schema fields survive that path too.
func officialPassThroughData(buffer: Data, originalLyrics: Lyrics) -> Data {
    if UserDefaults.lyricsColors.displayOriginalColors {
        return buffer
    }
    var lyrics = originalLyrics
    applyLyricsColors(&lyrics, originalLyrics: originalLyrics)
    return (try? lyrics.serializedData()) ?? buffer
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
    if !BaseLyricsGroup.isActive || complete {
        // Keep the current-track signal the replacement path used to give
        // the karaoke store on every lyrics request.
        if let trackId = extractTrackId(from: path) {
            KaraokePlaybackTracker.shared.updateTrackIdFromLyricsFetch(trackId)
        }
        writeDebugLog("[Lyrics] official pass-through for \(path) (complete=\(complete), source=\(UserDefaults.lyricsSource))")
        return officialPassThroughData(buffer: buffer, originalLyrics: originalLyrics)
    }

    return (try? eeveeLyricsData(path, originalLyrics: originalLyrics, task: task)) ?? buffer
}
