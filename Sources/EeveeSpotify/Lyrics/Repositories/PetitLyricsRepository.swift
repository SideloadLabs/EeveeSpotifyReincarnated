import Foundation

class PetitLyricsRepository: LyricsRepository {
    private let url = "https://p1.petitlyrics.com/api/GetPetitLyricsData.php"
    private let session: URLSession

    init() {
        let configuration = URLSessionConfiguration.default
        configuration.httpAdditionalHeaders = [
            "Content-Type": "application/x-www-form-urlencoded"
        ]
        
        session = URLSession(configuration: configuration)
    }
    
    private func perform(_ data: [String: Any]) throws -> PetitResponse {
        var finalData = data

        finalData["clientAppId"] = "p1110417"
        finalData["terminalType"] = 10
        
        guard let requestUrl = URL(string: url) else {
            throw LyricsError.unknownError
        }

        var request = URLRequest(url: requestUrl)
        
        request.httpMethod = "POST"
        request.httpBody = finalData.queryString.data(using: .utf8)

        let semaphore = DispatchSemaphore(value: 0)
        var data: Data?
        var error: Error?
        
        var statusCode = 0

        let task = session.dataTask(with: request) { responseData, response, err in
            error = err
            data = responseData
            statusCode = (response as? HTTPURLResponse)?.statusCode ?? 0
            semaphore.signal()
        }

        try LyricsDownloadHTTP.start(task)
        // Bounded wait (audit P4): this session uses the default
        // configuration (60s request timeout), so a completion that
        // never arrives would block the calling worker indefinitely.
        // 5s is generous for this API, and getLyrics makes at most two
        // sequential calls (search + fetch), so one lookup stays within
        // 10s. A timeout is a transient failure, like a network error.
        try LyricsDownloadHTTP.wait(semaphore, task: task, timeout: 5)

        if let error = error {
            throw error
        }

        // A 429 must reach the caller as a rate limit (audit D1),
        // not as an undecodable body.
        if statusCode == 429 {
            writeDebugLog("[PetitLyrics] Rate limited (HTTP 429)")
            throw LyricsRequestLimitError()
        }

        guard let data,
              let response = try? XMLDecoder().decode(PetitResponse.self, from: data) else {
            throw LyricsError.decodingError
        }

        return response
    }
    
    
    /// Whether a returned Petit song is the queried track. The
    /// server-side search is comparatively strict (title+artist AND),
    /// but its answer was adopted with no check at all; a song whose
    /// title or artist does not verify is a miss, not a result. The
    /// duration joins the check when both sides know one (the search
    /// response carries it in milliseconds): LRCLIB's verification
    /// has always compared durations, and a same-title different
    /// edition is exactly what this catches (audit PT-2).
    private func songMatchesQuery(_ song: PetitSong, query: LyricsSearchQuery) -> Bool {
        guard let artist = song.artist else {
            return false
        }

        guard LyricsMatchVerification.titlesMatch(queryTitle: query.title, candidateTitle: song.title),
              LyricsMatchVerification.artistsMatch(queryArtist: query.primaryArtist, candidateArtist: artist) else {
            return false
        }

        guard let durationMs = song.duration, durationMs > 0 else {
            return true
        }

        return LyricsMatchVerification.durationsCompatible(
            querySeconds: query.durationSeconds,
            candidateSeconds: durationMs / 1000
        )
    }

    /// Whether the song's ISRC is the query's ISRC — the same
    /// recording by definition, so an answer that carries it may be
    /// adopted on that alone (the title/artist forms in a catalogue
    /// need not resemble Spotify's).
    private func songIsQueryRecording(_ song: PetitSong, query: LyricsSearchQuery) -> Bool {
        guard let wanted = query.isrc, !wanted.isEmpty,
              let candidate = song.isrc, !candidate.isEmpty else {
            return false
        }

        return candidate.caseInsensitiveCompare(wanted) == .orderedSame
    }

    /// Whether a song may be adopted for the query. The title/artist
    /// (and duration) verification is the rule; adoption on the
    /// ISRC's say-so alone survives only when the query carries no
    /// title to verify against. That exception used to be
    /// unconditional on the ISRC path, which made the check circular:
    /// a query carrying *another track's* ISRC (the metadata capture
    /// once let one ride into the next track's query) was answered
    /// with that track's record, whose ISRC duly "matched" the
    /// query's — the record was never judged against the track the
    /// query actually names. With a title in hand, a record that
    /// fails the title/artist check is another track, never an
    /// adoption, whichever path found it.
    private func songVerifiedForAdoption(_ song: PetitSong, query: LyricsSearchQuery, adoptedByIsrc: Bool) -> Bool {
        if songMatchesQuery(song, query: query) {
            return true
        }

        guard adoptedByIsrc, query.title.isEmpty else {
            return false
        }

        return songIsQueryRecording(song, query: query)
    }

    /// Looks the recording up by ISRC alone (`key_isrc`, measured to
    /// return the exact record — wordsSynced included — for an ISRC
    /// the catalogue holds). Returns nil when the catalogue's answer
    /// carries no verified song for the query, so the caller falls
    /// back to the title search; transport failures and rate limits
    /// still throw, as in the title path.
    private func searchSongByIsrc(_ query: LyricsSearchQuery) throws -> PetitSong? {
        let response = try perform(["key_isrc": query.isrc ?? ""])

        return response.songs.first {
            songIsQueryRecording($0, query: query)
                && songVerifiedForAdoption($0, query: query, adoptedByIsrc: true)
        }
    }

    private func searchSong(_ query: LyricsSearchQuery) throws -> PetitSong {
        let response = try perform(
            ["key_title": query.title, "key_artist": query.primaryArtist, "max_count": 1]
        )

        guard let song = response.songs.first else {
            throw LyricsError.noSuchSong
        }

        guard songMatchesQuery(song, query: query) else {
            writeDebugLog("[Petit] Search result \(song.title)/\(song.artist ?? "?") failed verification against \(query.title)/\(query.primaryArtist), treating as a miss")
            throw LyricsError.noSuchSong
        }

        return song
    }
    
    
    private func getSong(_ lyricsId: Int, availableLyricsType: PetitLyricsType) throws -> PetitSong {
        var lyricsType: PetitLyricsType
        
        if availableLyricsType == .linesSynced {
            lyricsType = .plain
        }
        else {
            lyricsType = availableLyricsType
        }
        
        let response = try perform(
            ["key_lyricsId": lyricsId, "lyricsType": lyricsType.rawValue]
        )
        
        guard let song = response.songs.first else {
            throw LyricsError.noSuchSong
        }
        
        return song
    }
    
    
    func getLyrics(_ query: LyricsSearchQuery, options: LyricsOptions) throws -> LyricsDto {
        // With an ISRC known, ask for the recording itself first: the
        // title search's ambiguities (same-title songs, notation and
        // featuring differences) never arise. A catalogue that does
        // not hold the ISRC answers with no matching song, and the
        // title search below runs exactly as before (audit PT-1).
        var adoptedByIsrc = false
        let searchResult: PetitSong

        if let isrc = query.isrc, !isrc.isEmpty, let hit = try searchSongByIsrc(query) {
            searchResult = hit
            adoptedByIsrc = true
            writeDebugLog("[Petit] ISRC lookup adopted lyricsId \(hit.lyricsId) for \(isrc)")
        } else {
            searchResult = try searchSong(query)
        }

        // A Petit record for this recording also supplies the ISRC
        // for later resolutions of the same track.
        if let isrc = searchResult.isrc, !isrc.isEmpty, !query.spotifyTrackId.isEmpty {
            learnCapturedTrackIsrc(trackId: query.spotifyTrackId, isrc: isrc)
        }

        var song = try getSong(
            searchResult.lyricsId,
            availableLyricsType: searchResult.availableLyricsType
        )

        // Asked for word timing, the server now answers with its line timing, in a
        // binary format that is not read here. The plain text is still served.
        if song.lyricsType == .linesSynced {
            song = try getSong(searchResult.lyricsId, availableLyricsType: .plain)
        }

        // The fetched record is verified again: its lyrics are what
        // gets served, so it — not only the search hit that pointed at
        // it — must be the queried track. The title/artist (and
        // duration) check decides on every path; the ISRC path's old
        // shortcut (the record's ISRC matching the query's ISRC is
        // proof enough) was circular whenever the query's ISRC was
        // itself another track's, so it survives only for queries
        // with no title to verify against (see
        // songVerifiedForAdoption).
        guard songVerifiedForAdoption(song, query: query, adoptedByIsrc: adoptedByIsrc) else {
            writeDebugLog("[Petit] Fetched song \(song.title)/\(song.artist ?? "?") failed verification against \(query.title)/\(query.primaryArtist), treating as a miss")
            throw LyricsError.noSuchSong
        }
        
        guard let lyricsData = Data(base64Encoded: song.lyricsData) else {
            throw LyricsError.decodingError
        }
        
        switch song.lyricsType {
            
        case .wordsSynced:
            guard let lyrics = try? XMLDecoder().decode(PetitLyricsData.self, from: lyricsData) 
            else {
                throw LyricsError.decodingError
            }

            // The wordsSynced record carries per-word timing: publish
            // it as channel-B karaoke, the same pattern Spicy and
            // LiriQo use, so Petit can act as a word-sync donor
            // (overnight analysis B). No extra request — the timing
            // was already in this response and used to be discarded.
            if let karaoke = lyrics.karaokeLyrics() {
                if LyricsDownloadHTTP.isDownloading {
                    LyricsDownloadHTTP.downloadedKaraoke = karaoke
                } else if !query.spotifyTrackId.isEmpty {
                    // Recorded, not published, like the other sources (audit2 A-1).
                    KaraokeLyricsStore.shared.recordParsed(trackId: query.spotifyTrackId, lyrics: karaoke)
                }
            }
            
            return LyricsDto(
                lines: lyrics.lines.map {
                    LyricsLineDto(
                        content: $0.linestring,
                        offsetMs: $0.words.first?.starttime ?? 0
                    )
                },
                timeSynced: true,
                romanization: lyrics.lines.map { $0.linestring }.canBeRomanized
                    ? .canBeRomanized
                    : .original
            )
            
        case .plain:
            guard let stringLyrics = String(data: lyricsData, encoding: .utf8) else {
                throw LyricsError.decodingError
            }
            let lines = stringLyrics.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
            
            return LyricsDto(
                lines: lines.map { LyricsLineDto(content: $0) },
                timeSynced: false,
                romanization: lines.canBeRomanized ? .canBeRomanized : .original
            )
            
        default:
            throw LyricsError.decodingError
        }
    }
}
