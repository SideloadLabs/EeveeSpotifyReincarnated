import Foundation

/// Lyrics source backed by lrc.red: a large, CDN-cached catalogue
/// keyed by ISRC with line- and word-synced lyrics, fast enough to
/// hit on every track change. Word-synced results are published to
/// `KaraokeLyricsStore` like SpicyLyrics does. If lrc.red has nothing
/// for a track, the error propagates and the existing Genius fallback
/// in CustomLyrics takes over as the final fallback.
///
/// Where lrc.red supplies a translation that can be aligned to the
/// lyric lines with certainty — a TTML translation keyed by line —
/// it is revived into `LyricsDto.translation`; the display plumbing
/// for it (LyricsDto.toSpotifyLyricsData) was never removed.
/// Plain-text translations whose line count differs from the body
/// are deliberately not used: a shifted translation is worse than
/// none. Every adopted translation passes the shared guard in
/// `LyricsTranslationVerification`, which drops a "translation" that is the
/// original lyrics again.
///
/// lrc.red's terms require an identifying User-Agent and a visible
/// credit, so every request carries the app name + repository link
/// (see `LyricsProviderSupport.userAgent`) and every returned
/// LyricsDto carries providerCredit "lrc.red".
class LrcRedLyricsRepository: LyricsRepository {
    static let shared = LrcRedLyricsRepository()

    private let session: URLSession

    private static let baseUrl = "https://lrc.red"

    private init() {
        session = LyricsProviderSupport.makeSession(timeout: 10)
    }

    // MARK: - LyricsRepository

    func getLyrics(_ query: LyricsSearchQuery, options: LyricsOptions) throws -> LyricsDto {
        // The catalogue's canonical form is the ISRC-keyed URL, so a
        // query that carries an ISRC goes straight to the record and
        // skips the title search with all its failure modes (stripped
        // featuring credits, apostrophes, hit-selection mistakes —
        // audit LR-3). Only a definitive miss falls back to the
        // search; a rate limit or transport failure still propagates.
        //
        // The record the shortcut returns is verified against the
        // query before anything is adopted (see
        // lrcRedRecordMatchesQuery): the shortcut used to adopt it
        // blind, so a query carrying another track's ISRC — the
        // metadata capture once let a previous track's ISRC ride
        // into the next track's query — served that track's lyrics
        // under this track's ID. A record that fails verification is
        // a miss on this path, and the search below decides.
        if let isrc = query.isrc, !isrc.isEmpty {
            do {
                let track = try fetchLrcRedTrack(isrc: isrc)
                guard lrcRedRecordMatchesQuery(track, requestedIsrc: isrc, query: query) else {
                    writeDebugLog("[lrc.red] Direct record for ISRC \(isrc) (\(track.title ?? "?")/\(track.artist ?? "?")) does not match \(query.title)/\(query.primaryArtist), falling back to search")
                    throw LyricsError.noSuchSong
                }
                return try lyrics(for: track, isrc: isrc, query: query)
            } catch LyricsError.noSuchSong {
                writeDebugLog("[lrc.red] No direct record for ISRC \(isrc), falling back to search")
            }
        }

        let isrc = try searchLrcRed(query: query)
        let track = try fetchLrcRedTrack(isrc: isrc)
        return try lyrics(for: track, isrc: isrc, query: query)
    }

    private func lyrics(for track: LrcRedTrackResponse, isrc: String, query: LyricsSearchQuery) throws -> LyricsDto {
        // The search path verified the hit; the record actually
        // fetched by ISRC is what gets served, so judge it too
        // when it names itself. A record naming a different title
        // or artist than the verified hit is not this track,
        // however the catalogue filed it.
        if let title = track.title, let artist = track.artist,
           !LyricsMatchVerification.titlesMatch(queryTitle: query.title, candidateTitle: title)
            || !LyricsMatchVerification.artistsMatch(queryArtist: query.primaryArtist, candidateArtist: artist) {
            writeDebugLog("[lrc.red] Fetched record \(title)/\(artist) does not match \(query.title)/\(query.primaryArtist)")
            throw LyricsError.noSuchSong
        }

        if track.sync == "word" || track.sync == "line" {
            return try fetchLrcRedSyncedLyrics(isrc: isrc, track: track, query: query)
        }
        // "none" (or unknown): the track exists but has no timing.
        // The TTML still carries the text, so serve it as plain lyrics.
        return try fetchLrcRedPlainLyrics(isrc: isrc, track: track)
    }

    private func searchLrcRed(query: LyricsSearchQuery) throws -> String {
        var page = try fetchLrcRedSearchPage(title: query.title, artist: query.primaryArtist)
        var hits = page.hits
        if hits.isEmpty, query.primaryArtist.contains(where: { !$0.isASCII }) {
            // The catalogue indexes romanized names; a localized
            // artist name searches to zero hits (33-byte response,
            // device log 2026-12-14). Retry by title alone — hits
            // still face verification below.
            writeDebugLog("[lrc.red] No hits with localized artist \(query.primaryArtist), retrying title-only")
            page = try fetchLrcRedSearchPage(title: query.title, artist: "")
            hits = page.hits
        }
        // The title the current page chain belongs to: an `after`
        // token only continues the search that issued it, so the
        // pagination below must reuse whichever title produced `page`.
        var pageTitle = query.title

        if hits.isEmpty {
            // lrc.red search matches against its catalog titles, which omit
            // "(feat. …)"-style suffixes that Spotify track titles carry —
            // searching with the raw title returns zero hits for such tracks
            // (verified with Koruru "Our Memories (feat. Nakasa)"). Retry
            // once with the stripped title before giving up.
            let strippedTitle = query.title.strippedTrackTitle

            if strippedTitle != query.title {
                writeDebugLog("[lrc.red] No hits for raw title \(query.title), retrying with stripped title \(strippedTitle)")
                page = try fetchLrcRedSearchPage(title: strippedTitle, artist: query.primaryArtist)
                hits = page.hits
                pageTitle = strippedTitle
            }
        }

        // Follow the pagination only while no hit fully matches: the
        // right edition may sit on a later page, unreachable before
        // (audit LR-2). A page that already holds a full match costs
        // no extra request, and the walk is capped at three pages so
        // a pathological catalogue cannot multiply requests.
        var pagesFetched = 1
        while let next = page.next, pagesFetched < 3,
              !hits.contains(where: { lrcRedHitClass($0, query: query) == 2 }) {
            page = try fetchLrcRedSearchPage(title: pageTitle, artist: query.primaryArtist, after: next)
            hits += page.hits
            pagesFetched += 1
        }

        guard !hits.isEmpty else {
            throw LyricsError.noSuchSong
        }

        // No verified hit, no lyrics. This used to fall back to
        // hits[0] — the catalogue's first guess, adopted with no
        // check at all — so a track lrc.red has nothing for (an
        // instrumental, say) was served whatever the search
        // returned first, and that answer was then saved under
        // this track. A title-only match (class 1, artist
        // disagreeing) is not verification either: same-title
        // songs by other artists are exactly the unrelated lyrics
        // that must not attach.
        guard let hit = bestLrcRedHit(hits, query: query),
              LyricsMatchVerification.durationsCompatible(
                querySeconds: query.durationSeconds, candidateSeconds: hit.duration),
              lrcRedHitClass(hit, query: query) == 2
                || localizedArtistHitAccepted(hit, query: query) else {
            writeDebugLog("[lrc.red] No verified hit for \(query.title)/\(query.primaryArtist) among \(hits.count) hit(s)")
            throw LyricsError.noSuchSong
        }

        guard let isrc = hit.isrc, !isrc.isEmpty else {
            throw LyricsError.noSuchSong
        }

        return isrc
    }

    /// Title match with a localized (non-ASCII) query artist whose
    /// romanized form cannot word-match the catalogue name
    /// (レディー・ガガ vs Lady Gaga): accepted only with a close
    /// duration, so a same-title song by another artist (different
    /// length, and no localized-name excuse) still fails.
    private func localizedArtistHitAccepted(_ hit: LrcRedSearchResponse.Hit, query: LyricsSearchQuery) -> Bool {
        guard lrcRedHitClass(hit, query: query) == 1,
              query.primaryArtist.contains(where: { !$0.isASCII }),
              let querySeconds = query.durationSeconds,
              let hitDuration = hit.duration else { return false }
        let accepted = abs(Double(querySeconds) - hitDuration) <= 3
        if accepted {
            writeDebugLog("[lrc.red] Localized-artist hit accepted for \(query.title)/\(query.primaryArtist): \(hit.title ?? "?")/\(hit.artist ?? "?") duration \(hitDuration) vs \(querySeconds)")
        }
        return accepted
    }

    private func fetchLrcRedSearchPage(title: String, artist: String, after: String? = nil) throws -> (hits: [LrcRedSearchResponse.Hit], next: String?) {
        // lrc.red search fails on queries containing apostrophes
        // (observed by other integrators), so strip them beforehand.
        let searchText = "\(title) \(artist)".removingApostrophes
        var parameters = ["q": searchText]
        if let after {
            parameters["after"] = after
        }
        let stringUrl = "\(Self.baseUrl)/search.json?\(parameters.queryString)"

        let (data, statusCode) = try LyricsProviderSupport.perform(stringUrl, session: session, logTag: "lrc.red")

        guard statusCode == 200 else {
            LyricsProviderSupport.logHttpFailure(logTag: "lrc.red", statusCode: statusCode, context: "Search for \(title)/\(artist)")
            throw LyricsError.noSuchSong
        }

        let response: LrcRedSearchResponse
        do {
            response = try JSONDecoder().decode(LrcRedSearchResponse.self, from: data)
        } catch {
            let body = String(data: data, encoding: .utf8) ?? "<non-utf8>"
            writeDebugLog("[lrc.red] Search decode error: \(error). Body: \(body.prefix(300))")
            throw LyricsError.decodingError
        }

        return (response.hits ?? [], response.next)
    }

    /// How well a hit matches the query: 2 when title and artist
    /// both verify, 1 for a title-only match, 0 otherwise. The
    /// judgement is LyricsMatchVerification's, shared with the
    /// other sources — not a local normalization. The local one
    /// stripped "(...)" suffixes and "- ..." tails before
    /// comparing, so "X (Instrumental)" and the vocal "X"
    /// normalized to the same title and the vocal record verified
    /// as a full match for the instrumental track. The shared
    /// check compares version descriptors, so that pair is
    /// rejected, while packaging-only differences (remaster,
    /// featuring credits on one side) still match.
    private func lrcRedHitClass(_ hit: LrcRedSearchResponse.Hit, query: LyricsSearchQuery) -> Int {
        guard LyricsMatchVerification.titlesMatch(
            queryTitle: query.title, candidateTitle: hit.title ?? "") else {
            return 0
        }

        return LyricsMatchVerification.artistsMatch(
            queryArtist: query.primaryArtist, candidateArtist: hit.artist ?? "") ? 2 : 1
    }

    /// Whether a record fetched by the ISRC shortcut is the queried
    /// track. The search path never adopts a hit without judging it
    /// against the query (lrcRedHitClass); the shortcut adopted its
    /// record with no judgement at all, which is what turned a
    /// wrong ISRC on the query into another track's lyrics. The bar
    /// is the search's full match — normalized title *and* artist —
    /// plus the record's own ISRC agreeing with the requested one
    /// when it carries one. A record that names neither title nor
    /// artist cannot be judged and is not adopted on the shortcut;
    /// the search path (which judges the catalogue's hits the same
    /// way) remains the fallback either way.
    private func lrcRedRecordMatchesQuery(_ track: LrcRedTrackResponse, requestedIsrc: String, query: LyricsSearchQuery) -> Bool {
        if let recordIsrc = track.isrc, !recordIsrc.isEmpty,
           recordIsrc.caseInsensitiveCompare(requestedIsrc) != .orderedSame {
            return false
        }

        guard let title = track.title, let artist = track.artist else {
            return false
        }

        let record = LrcRedSearchResponse.Hit(
            isrc: track.isrc, title: title, artist: artist, album: nil, duration: nil
        )

        if lrcRedHitClass(record, query: query) == 2 { return true }
        // ISRC equality plus a title match is identity enough: the
        // artist name may be localized on Spotify's side
        // (ブルーノ・マーズ vs Bruno Mars, device log 2026-12-14)
        // while the record carries the romanized name. A wrong
        // ISRC still fails the title check.
        let isrcMatches = track.isrc?.caseInsensitiveCompare(requestedIsrc) == .orderedSame
        return isrcMatches && LyricsMatchVerification.titlesMatch(
            queryTitle: query.title, candidateTitle: title)
    }

    /// Prefers a hit whose normalized title and artist both match the
    /// query, then a title-only match; within the best class, the hit
    /// whose duration is closest to the query's wins when the query
    /// carries one (see LrcRedHitSelection).
    private func bestLrcRedHit(_ hits: [LrcRedSearchResponse.Hit], query: LyricsSearchQuery) -> LrcRedSearchResponse.Hit? {
        guard let index = LrcRedHitSelection.bestIndex(
            classes: hits.map { lrcRedHitClass($0, query: query) },
            durations: hits.map(\.duration),
            durationSeconds: query.durationSeconds
        ) else {
            return nil
        }

        return hits[index]
    }

    private func fetchLrcRedTrack(isrc: String) throws -> LrcRedTrackResponse {
        let (data, statusCode) = try LyricsProviderSupport.perform(
            "\(Self.baseUrl)/s/\(isrc).json",
            session: session,
            logTag: "lrc.red"
        )

        guard statusCode == 200 else {
            LyricsProviderSupport.logHttpFailure(logTag: "lrc.red", statusCode: statusCode, context: "Track metadata for \(isrc)")
            throw LyricsError.noSuchSong
        }

        do {
            return try JSONDecoder().decode(LrcRedTrackResponse.self, from: data)
        } catch {
            writeDebugLog("[lrc.red] Track decode error for \(isrc): \(error)")
            throw LyricsError.decodingError
        }
    }

    private func fetchLrcRedSyncedLyrics(
        isrc: String,
        track: LrcRedTrackResponse,
        query: LyricsSearchQuery
    ) throws -> LyricsDto {
        let lrcUrl = track.files?.lrc ?? "\(Self.baseUrl)/s/\(isrc).lrc"
        let (data, statusCode) = try LyricsProviderSupport.perform(lrcUrl, session: session, logTag: "lrc.red")

        guard statusCode == 200 else {
            LyricsProviderSupport.logHttpFailure(logTag: "lrc.red", statusCode: statusCode, context: "Synced lyrics file for \(isrc)")
            throw LyricsError.noSuchSong
        }

        guard let lrcText = String(data: data, encoding: .utf8) else {
            throw LyricsError.noSuchSong
        }

        var timedLines: [(startMs: Int, text: String, words: [LrcRedTimedWord], endMs: Int?)] = []

        for rawLine in lrcText.components(separatedBy: "\n") {
            let line = rawLine.trimmingCharacters(in: .whitespaces)

            // Lines without a leading timestamp are metadata tags
            // ([ti:], [ar:], [length:], ...) or untimed text — skip them.
            guard let match = line.firstMatch(
                "\\[(?<minute>\\d+):(?<seconds>\\d+\\.\\d+|\\d+)\\] ?(?<content>.*)"
            ) else {
                continue
            }

            var captures: [String: String] = [:]

            for name in ["minute", "seconds", "content"] {
                let matchRange = match.range(withName: name)

                if let substringRange = Range(matchRange, in: line) {
                    captures[name] = String(line[substringRange])
                }
            }

            guard let minute = captures["minute"].flatMap(Int.init),
                  let seconds = captures["seconds"].flatMap(Float.init),
                  let content = captures["content"] else {
                continue
            }

            let parsed = parseEnhancedLrcLine(content)

            timedLines.append((
                startMs: minute * 60 * 1000 + Int(seconds * 1000),
                text: parsed.text,
                words: parsed.words,
                endMs: parsed.endMs
            ))
        }

        guard !timedLines.isEmpty else {
            throw LyricsError.noSuchSong
        }

        var lines: [LyricsLineDto] = []
        var karaokeLines: [KaraokeLineDto] = []
        let hasWordTimedLines = timedLines.contains { !$0.words.isEmpty }

        for (index, timedLine) in timedLines.enumerated() {
            lines.append(LyricsLineDto(
                content: timedLine.text.lyricsNoteIfEmpty,
                offsetMs: timedLine.startMs
            ))

            // The line's own closing time, never past the start of the next line.
            let nextStartMs = index + 1 < timedLines.count ? timedLines[index + 1].startMs : nil
            let lineEndMs = min(
                timedLine.endMs ?? nextStartMs ?? timedLine.startMs + 4000,
                nextStartMs ?? Int.max
            )

            if !timedLine.words.isEmpty {
                var syllables: [KaraokeSyllableDto] = []

                for (wordIndex, word) in timedLine.words.enumerated() {
                    let wordEndMs = wordIndex + 1 < timedLine.words.count
                        ? timedLine.words[wordIndex + 1].startMs
                        : lineEndMs

                    syllables.append(KaraokeSyllableDto(
                        text: word.text,
                        startMs: word.startMs,
                        endMs: wordEndMs,
                        isPartOfWord: false
                    ))
                }

                karaokeLines.append(KaraokeLineDto(
                    syllables: syllables.markingWordBoundaries(lineText: timedLine.text),
                    startMs: timedLine.startMs,
                    endMs: lineEndMs
                ))
            } else if hasWordTimedLines, !timedLine.text.isEmpty {
                // Mixed track: this line has no word timings, but other
                // lines do — and because a karaoke entry is published
                // below, CustomLyrics' line-synced fill (which skips
                // tracks that already have an entry) would never cover
                // this line. Fill it the way SpicyLyrics fills Line-type
                // songs: split the line into words that all light up at
                // the line's start. Pure line tracks (no word timings
                // anywhere) still publish nothing here and keep using
                // that shared fill.
                let pseudoSyllables = timedLine.text
                    .split(whereSeparator: { $0.isWhitespace })
                    .map {
                        KaraokeSyllableDto(
                            text: String($0),
                            startMs: timedLine.startMs,
                            endMs: timedLine.startMs,
                            isPartOfWord: false
                        )
                    }

                if !pseudoSyllables.isEmpty {
                    karaokeLines.append(KaraokeLineDto(
                        syllables: pseudoSyllables,
                        startMs: timedLine.startMs,
                        endMs: lineEndMs
                    ))
                }
            }
        }

        if !karaokeLines.isEmpty {
            let karaoke = KaraokeLyricsDto(
                lines: karaokeLines,
                songWriters: track.songwriters ?? [],
                providerCode: nil,
                providerName: "lrc.red"
            )
            // A download saves the word timing with its text, like the
            // other word-sync providers do; playback records it in
            // the karaoke store for the harvest — recorded, not
            // published: the display slot is written only by the
            // delivery paths, never as a parse side effect (audit2
            // A-1). Without this branch the cascade's download walk
            // never saw lrc.red's word sync at all — its candidate
            // always arrived karaoke-less, so no rank could adopt
            // word sync from lrc.red offline (karaoke-priority
            // verification, R3).
            if LyricsDownloadHTTP.isDownloading {
                LyricsDownloadHTTP.downloadedKaraoke = karaoke
            } else {
                KaraokeLyricsStore.shared.recordParsed(
                    trackId: query.spotifyTrackId,
                    lyrics: karaoke
                )
            }
        }

        var dto = LyricsDto(
            lines: lines,
            timeSynced: true,
            romanization: lines.map(\.content).canBeRomanized ? .canBeRomanized : .original,
            providerCredit: "lrc.red"
        )

        // The synced DTO is built from the .lrc file, but the track's
        // TTML can carry a translation keyed by line — the same
        // document the plain path reads. Attach it under the strict
        // gate in lrcRedSyncedTranslation; any doubt leaves the DTO
        // untranslated rather than risking a shifted translation.
        if dto.translation == nil {
            dto.translation = LyricsTranslationVerification.verified(
                lrcRedSyncedTranslation(
                    isrc: isrc,
                    track: track,
                    lineTexts: timedLines.map(\.text)
                ),
                originalLines: timedLines.map(\.text)
            )
        }

        return dto
    }

    /// Splits one enhanced-LRC line body into its plain text and its
    /// word timings. Word tags look like `<00:28.25>the ` — the text after
    /// a tag runs until the next tag and usually carries its own spacing.
    /// A last tag with no text after it is the time the line ends.
    private func parseEnhancedLrcLine(_ content: String) -> (text: String, words: [LrcRedTimedWord], endMs: Int?) {
        guard content.contains("<") else {
            return (content, [], nil)
        }

        guard let regex = try? NSRegularExpression(
            pattern: "<(?<minute>\\d+):(?<seconds>\\d+\\.\\d+|\\d+)>(?<segment>[^<]*)"
        ) else {
            return (content.removeMatches("<[^>]*>"), [], nil)
        }

        var rawText = ""
        var endMs: Int?
        var words: [LrcRedTimedWord] = []

        for match in regex.matches(in: content, range: content.range) {
            var captures: [String: String] = [:]

            for name in ["minute", "seconds", "segment"] {
                let matchRange = match.range(withName: name)

                if let substringRange = Range(matchRange, in: content) {
                    captures[name] = String(content[substringRange])
                }
            }

            guard let minute = captures["minute"].flatMap(Int.init),
                  let seconds = captures["seconds"].flatMap(Float.init),
                  let segment = captures["segment"] else {
                continue
            }

            rawText += segment

            let wordText = segment.trimmingCharacters(in: .whitespaces)
            let timeMs = minute * 60 * 1000 + Int(seconds * 1000)
            if wordText.isEmpty {
                endMs = timeMs
            } else {
                words.append(LrcRedTimedWord(text: wordText, startMs: timeMs))
                endMs = nil
            }
        }

        if words.isEmpty {
            // Tags present but none of them were word timings.
            return (content.removeMatches("<[^>]*>"), [], nil)
        }

        return (rawText.trimmingCharacters(in: .whitespaces), words, endMs)
    }

    private func fetchLrcRedPlainLyrics(isrc: String, track: LrcRedTrackResponse) throws -> LyricsDto {
        let ttmlUrl = track.files?.ttml ?? "\(Self.baseUrl)/s/\(isrc).ttml"
        let (data, statusCode) = try LyricsProviderSupport.perform(ttmlUrl, session: session, logTag: "lrc.red")

        guard statusCode == 200 else {
            LyricsProviderSupport.logHttpFailure(logTag: "lrc.red", statusCode: statusCode, context: "TTML for \(isrc)")
            throw LyricsError.noSuchSong
        }

        let parserDelegate = LyricsTTMLParser()
        let xmlParser = XMLParser(data: data)
        xmlParser.delegate = parserDelegate

        guard xmlParser.parse(), !parserDelegate.lineEntries.isEmpty else {
            throw LyricsError.noSuchSong
        }

        let texts = parserDelegate.lineEntries.map(\.text)

        var dto = LyricsDto(
            lines: texts.map { LyricsLineDto(content: $0) },
            timeSynced: false,
            romanization: texts.canBeRomanized ? .canBeRomanized : .original,
            providerCredit: "lrc.red"
        )

        // The plain lines come from this very document, so a translation
        // keyed to the same lines aligns exactly — the parser only
        // returns one when every line's key resolves (see its comment).
        dto.translation = LyricsTranslationVerification.verified(
            parserDelegate.translation(matchingLineKeys: parserDelegate.lineEntries.map(\.key)),
            originalLines: texts
        )

        return dto
    }


    /// Fetches the track's TTML once more on the synced path and
    /// extracts its embedded translation, but only when alignment
    /// with the DTO built from the .lrc file is exact: the TTML's
    /// line texts must equal the DTO's line texts in count and in
    /// every position. The translation itself is then keyed by line
    /// through the parser, which additionally requires every key to
    /// resolve. Any failure — fetch, parse, count or text mismatch,
    /// missing keys — returns nil; a missing or shifted translation
    /// must never fail or corrupt a synced result that already works.
    private func lrcRedSyncedTranslation(
        isrc: String,
        track: LrcRedTrackResponse,
        lineTexts: [String]
    ) -> LyricsTranslationDto? {
        let ttmlUrl = track.files?.ttml ?? "\(Self.baseUrl)/s/\(isrc).ttml"

        let data: Data

        do {
            let (fetchedData, statusCode) = try LyricsProviderSupport.perform(ttmlUrl, session: session, logTag: "lrc.red")

            guard statusCode == 200 else {
                LyricsProviderSupport.logHttpFailure(logTag: "lrc.red", statusCode: statusCode, context: "TTML (synced translation) for \(isrc)")
                return nil
            }

            data = fetchedData
        } catch {
            writeDebugLog("[lrc.red] TTML fetch for synced translation of \(isrc) failed: \(error)")
            return nil
        }

        let parserDelegate = LyricsTTMLParser()
        let xmlParser = XMLParser(data: data)
        xmlParser.delegate = parserDelegate

        guard xmlParser.parse() else {
            return nil
        }

        let entries = parserDelegate.lineEntries

        guard entries.count == lineTexts.count else {
            writeDebugLog("[lrc.red] Synced translation for \(isrc) rejected: TTML has \(entries.count) lines, DTO has \(lineTexts.count)")
            return nil
        }

        for (entry, lineText) in zip(entries, lineTexts) {
            guard entry.text == lineText else {
                writeDebugLog("[lrc.red] Synced translation for \(isrc) rejected: TTML line text differs from the synced lyrics")
                return nil
            }
        }

        return LyricsTranslationVerification.verified(
            parserDelegate.translation(matchingLineKeys: entries.map(\.key)),
            originalLines: lineTexts
        )
    }
}

// MARK: - lrc.red word timing

private struct LrcRedTimedWord {
    var text: String
    var startMs: Int
}
