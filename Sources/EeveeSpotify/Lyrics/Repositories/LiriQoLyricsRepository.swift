import Foundation

/// Lyrics source backed by LiriQo, an aggregator over 11 providers
/// (Apple Music, Musixmatch, NetEase, PetitLyrics, LRCLIB, ...) that
/// often has a song the other sources do not — but it is slow
/// (several seconds) and tightly rate-limited, so it is only ever
/// queried once per track, without retries. Outcomes are cached in
/// memory for the session (LRU, 100 entries) so repeat plays never
/// re-ask — but only definitive outcomes are cached: a 429, a server
/// error or a network failure is never recorded as a miss, so a
/// rate-limited track is asked about again on the next play instead
/// of staying lyric-less for the whole session. If LiriQo has
/// nothing for a track, the error propagates and the existing Genius
/// fallback in CustomLyrics takes over as the final fallback.
///
/// Where an upstream supplies a translation that can be aligned to
/// the lyric lines with certainty — TTML translations keyed by
/// line, or a timestamped translation whose timestamps match the
/// lines exactly — it is revived into `LyricsDto.translation`; the
/// display plumbing for it (LyricsDto.toSpotifyLyricsData) was
/// never removed. Plain-text translations whose line count differs
/// from the body (NetEase's, which skips untranslated credit lines)
/// are deliberately not used: a shifted translation is worse than
/// none. Every adopted translation passes the shared guard in
/// `LyricsTranslationVerification`, which drops a "translation" that is the
/// original lyrics again.
///
/// LiriQo asks for attribution too, so its credits name the
/// upstream provider (e.g. "LiriQo (Apple Music)").
class LiriQoLyricsRepository: LyricsRepository {
    static let shared = LiriQoLyricsRepository()

    private let session: URLSession

    private static let baseUrl = "https://api.liriqo-alfarrizi.my.id/v1"

    // MARK: - Session cache

    /// One cached LiriQo outcome. A hit keeps only the DTOs needed to
    /// replay the result — never the raw response or extra metadata —
    /// and a miss is a bare marker. Memory-only: nothing is written to
    /// disk or UserDefaults, and the cache dies with the process.
    private enum LiriQoCacheEntry {
        case hit(dto: LyricsDto, karaoke: KaraokeLyricsDto?)
        case miss
    }

    private static let cacheCapacity = 100

    private let liriQoCacheLock = NSLock()
    private var liriQoCache: [String: LiriQoCacheEntry] = [:]
    private var liriQoCacheOrder: [String] = []

    private final class InFlightFetch {
        let done = DispatchSemaphore(value: 0)
        var outcome: Result<(dto: LyricsDto, karaoke: KaraokeLyricsDto?), Error>?
    }

    private var inFlight: [String: InFlightFetch] = [:]

    private init() {
        // LiriQo answers in ~6s on a good day; give it room, but only
        // ever ask once per track (see the type comment about its
        // rate limit).
        session = LyricsProviderSupport.makeSession(timeout: 30)
    }

    // MARK: - LyricsRepository

    /// Hands a fetched karaoke payload to its destination: during a
    /// download it is saved with the entry (`downloadedKaraoke`, the
    /// contract the other word-sync providers follow); in playback it
    /// is recorded in the karaoke store for the harvest — recorded,
    /// not published: the store's display slot is written only by
    /// the delivery paths, so a parse can no longer put unadopted
    /// word sync on screen ahead of the cascade's gate (audit2 A-1).
    /// Without this branch the cascade's download walk never saw
    /// LiriQo's word sync at all — its candidate always arrived
    /// karaoke-less, so no rank could adopt word sync from LiriQo
    /// offline (karaoke-priority verification, R3).
    private func publishKaraoke(_ karaoke: KaraokeLyricsDto, trackId: String) {
        if LyricsDownloadHTTP.isDownloading {
            LyricsDownloadHTTP.downloadedKaraoke = karaoke
        } else {
            KaraokeLyricsStore.shared.recordParsed(trackId: trackId, lyrics: karaoke)
        }
    }

    /// Cache-fronted entry point. A cached hit replays its DTOs
    /// (including the karaoke store handoff) without any network request;
    /// a cached miss rethrows `noSuchSong` so callers keep their existing
    /// fallback behaviour. Successes and definitive "no lyrics" outcomes
    /// are stored, so such a track is never asked about twice in a
    /// session — but transient failures (rate limit, server error,
    /// network error, undecodable body) are NOT stored: recording them
    /// as misses would pin a momentary failure as "no lyrics" until the
    /// app restarts.
    func getLyrics(_ query: LyricsSearchQuery, options: LyricsOptions) throws -> LyricsDto {
        let cacheKey = liriQoCacheKey(for: query, options: options)

        if let entry = cachedLiriQoEntry(for: cacheKey) {
            switch entry {
            case .hit(let dto, let karaoke):
                writeDebugLog("[LiriQo] Session cache hit for \(query.title)/\(query.primaryArtist)")

                if let karaoke {
                    publishKaraoke(karaoke, trackId: query.spotifyTrackId)
                }

                return dto
            case .miss:
                writeDebugLog("[LiriQo] Session cache hit (no lyrics) for \(query.title)/\(query.primaryArtist)")
                throw LyricsError.noSuchSong
            }
        }

        liriQoCacheLock.lock()
        if let running = inFlight[cacheKey] {
            liriQoCacheLock.unlock()
            writeDebugLog("[LiriQo] Waiting for the fetch already running for \(query.title)/\(query.primaryArtist)")

            guard running.done.wait(timeout: .now() + 40) == .success, let outcome = running.outcome else {
                throw LiriQoTransientError.transient
            }

            switch outcome {
            case .success(let result):
                if let karaoke = result.karaoke {
                    publishKaraoke(karaoke, trackId: query.spotifyTrackId)
                }
                return result.dto
            case .failure(let error):
                throw error
            }
        }
        let fetch = InFlightFetch()
        inFlight[cacheKey] = fetch
        liriQoCacheLock.unlock()

        defer {
            liriQoCacheLock.lock()
            inFlight[cacheKey] = nil
            liriQoCacheLock.unlock()
            fetch.done.signal()
            // Wake every waiter, not just one.
            for _ in 0..<8 { fetch.done.signal() }
        }

        do {
            let (dto, karaoke) = try fetchLiriQoLyrics(query, options: options)
            fetch.outcome = .success((dto: dto, karaoke: karaoke))
            storeLiriQoEntry(.hit(dto: dto, karaoke: karaoke), for: cacheKey)

            if let karaoke {
                publishKaraoke(karaoke, trackId: query.spotifyTrackId)
            }

            return dto
        } catch {
            fetch.outcome = .failure(error)

            // Only a definitive "no lyrics" may be remembered. Anything
            // else (LiriQoTransientError, URLError, decodingError, ...)
            // leaves no trace, so the next play asks again.
            if (error as? LyricsError) == .noSuchSong {
                storeLiriQoEntry(.miss, for: cacheKey)
            } else {
                writeDebugLog("[LiriQo] Transient failure for \(query.title)/\(query.primaryArtist), not caching: \(error)")
            }

            throw error
        }
    }

    /// The Spotify track ID is the stable identity; fall back to the
    /// normalized title/artist pair when a query carries none. The
    /// romanization flag is part of the key because a fetch with it on
    /// can return romanized line text (see fetchLiriQoLyrics) — replaying
    /// that for a romanization-off request, or vice versa, would be wrong.
    private func liriQoCacheKey(for query: LyricsSearchQuery, options: LyricsOptions) -> String {
        let base: String

        if !query.spotifyTrackId.isEmpty {
            base = "id:\(query.spotifyTrackId)"
        } else {
            base = "meta:\(LyricsProviderSupport.normalizedForMatch(query.title))|\(LyricsProviderSupport.normalizedForMatch(query.primaryArtist))"
        }

        return options.romanization ? base + "#rom" : base
    }

    private func cachedLiriQoEntry(for key: String) -> LiriQoCacheEntry? {
        liriQoCacheLock.lock()
        defer { liriQoCacheLock.unlock() }

        guard let entry = liriQoCache[key] else {
            return nil
        }

        // Refresh recency so replayed tracks survive eviction.
        liriQoCacheOrder.removeAll { $0 == key }
        liriQoCacheOrder.append(key)

        return entry
    }

    private func storeLiriQoEntry(_ entry: LiriQoCacheEntry, for key: String) {
        liriQoCacheLock.lock()
        defer { liriQoCacheLock.unlock() }

        liriQoCache[key] = entry
        liriQoCacheOrder.removeAll { $0 == key }
        liriQoCacheOrder.append(key)

        while liriQoCacheOrder.count > Self.cacheCapacity {
            liriQoCache[liriQoCacheOrder.removeFirst()] = nil
        }
    }

    /// The request parameters for one `/lyrics` call: by ISRC when
    /// one is given, else by title+artist — plus the query's duration
    /// whenever it is known. The server documents `duration` as part
    /// of candidate resolution (its own title+artist example carries
    /// it) but it was never sent (audit LQ-1).
    private func liriQoParameters(query: LyricsSearchQuery, isrc: String?) -> [String: String] {
        var parameters: [String: String] = [:]

        if let isrc {
            parameters["isrc"] = isrc
        } else {
            parameters["title"] = query.title
            parameters["artist"] = query.primaryArtist
        }

        if let durationSeconds = query.durationSeconds, durationSeconds > 0 {
            parameters["duration"] = String(durationSeconds)
        }

        return parameters
    }

    /// Performs one `/lyrics` request and decodes the response.
    /// HTTP-level failures keep their semantics in both modes (a rate
    /// limit or server failure is transient; another non-200 is a
    /// definitive miss). With `soft` set, a 200 that reports an API
    /// error, an undecodable body, or an empty result returns nil
    /// instead of throwing, so the caller can fall back to another
    /// query form; without it, those throw exactly as they always
    /// have (error field transient, the rest as noted inline).
    private func performLiriQoLyrics(_ parameters: [String: String], context: String, soft: Bool) throws -> LiriQoLyricsResponse? {
        let (data, statusCode) = try LyricsProviderSupport.perform(
            "\(Self.baseUrl)/lyrics?\(parameters.queryString)",
            session: session,
            logTag: "LiriQo"
        )

        guard statusCode == 200 else {
            LyricsProviderSupport.logHttpFailure(logTag: "LiriQo", statusCode: statusCode, context: context)

            // A rate limit or a server-side failure may clear by the next
            // play, so it must not be remembered as "no lyrics" (the
            // session cache only stores noSuchSong — see getLyrics).
            // A 404 means the aggregator has nothing for this query, and
            // other 4xx would repeat identically: both are definitive.
            if statusCode == 429 || statusCode >= 500 {
                throw LiriQoTransientError.transient
            }

            if soft {
                return nil
            }

            throw LyricsError.noSuchSong
        }

        let response: LiriQoLyricsResponse
        do {
            response = try JSONDecoder().decode(LiriQoLyricsResponse.self, from: data)
        } catch {
            let body = String(data: data, encoding: .utf8) ?? "<non-utf8>"
            writeDebugLog("[LiriQo] Decode error for \(context): \(error). Body: \(body.prefix(300))")

            if soft {
                return nil
            }

            throw LyricsError.decodingError
        }

        // LiriQo reports some failures as HTTP 200 with an error field.
        // Its wording does not say whether the failure is definitive, so
        // treat it as transient: the worst case is one repeated request
        // on the next play, never a session-long false "no lyrics".
        if let errorMessage = response.error, !errorMessage.isEmpty {
            writeDebugLog("[LiriQo] API error for \(context): \(errorMessage)")

            if soft {
                return nil
            }

            throw LiriQoTransientError.transient
        }

        if let count = response.count, count == 0 {
            if soft {
                return nil
            }

            throw LyricsError.noSuchSong
        }

        return response
    }

    private func fetchLiriQoLyrics(_ query: LyricsSearchQuery, options: LyricsOptions) throws -> (dto: LyricsDto, karaoke: KaraokeLyricsDto?) {
        // With an ISRC known, ask for the recording itself first: the
        // measured behaviour cuts both ways — one ISRC resolved
        // straight to word-synced lyrics, another returned only an
        // empty candidate the title search would have beaten — so an
        // ISRC answer that yields nothing usable falls back to the
        // title search unchanged (audit LQ-3). Rate limits and server
        // failures still propagate from either form: falling back on
        // those would just spend the limit faster.
        if let isrc = query.isrc, !isrc.isEmpty {
            if let response = try performLiriQoLyrics(
                liriQoParameters(query: query, isrc: isrc),
                context: "Lyrics for ISRC \(isrc)",
                soft: true
            ), let result = buildDto(from: response, query: query, options: options, requireTitleMatch: true) {
                return result
            }

            writeDebugLog("[LiriQo] ISRC lookup for \(isrc) yielded nothing usable, falling back to title search")
        }

        guard let response = try performLiriQoLyrics(
            liriQoParameters(query: query, isrc: nil),
            context: "Lyrics for \(query.title)/\(query.primaryArtist)",
            soft: false
        ) else {
            throw LyricsError.noSuchSong
        }

        guard let result = buildDto(from: response, query: query, options: options) else {
            throw LyricsError.noSuchSong
        }

        return result
    }

    /// Builds the DTOs from one decoded response, or nil when the
    /// response holds no usable candidate (the caller decides whether
    /// that is a fallback signal or a definitive miss).
    ///
    /// `requireTitleMatch` is set for answers to an ISRC request:
    /// the server resolved the ISRC, so its candidates are the
    /// recording the ISRC names — but if the query's ISRC was itself
    /// another track's (the metadata capture once let one ride into
    /// the next track's query), those candidates are that track, and
    /// their ISRC "matching" the query's proves nothing. A candidate
    /// is then adoptable only if its title also matches the queried
    /// track's; when none does, the answer counts as unusable and
    /// the caller falls back to the title search.
    private func buildDto(from response: LiriQoLyricsResponse, query: LyricsSearchQuery, options: LyricsOptions, requireTitleMatch: Bool = false) -> (dto: LyricsDto, karaoke: KaraokeLyricsDto?)? {
        // Pick the best usable candidate (primary is normally also in
        // tracks, and stays first in the list so it wins ties).
        let candidates = [response.primary].compactMap { $0 } + (response.tracks ?? [])

        guard let track = bestLiriQoTrack(candidates, query: query, requireTitleMatch: requireTitleMatch) else {
            return nil
        }

        // The served candidate — or the server's own resolution of
        // the query — names the recording's ISRC; keep it for later
        // resolutions of this track.
        if let learnedIsrc = track.isrc ?? response.metadata?.isrc, !learnedIsrc.isEmpty,
           !query.spotifyTrackId.isEmpty {
            learnCapturedTrackIsrc(trackId: query.spotifyTrackId, isrc: learnedIsrc)
        }

        let providerCredit: String
        if let upstreamProvider = track.upstreamProvider, !upstreamProvider.isEmpty {
            providerCredit = "LiriQo (\(upstreamProvider))"
        } else if let provider = track.provider, !provider.isEmpty {
            providerCredit = "LiriQo (\(provider))"
        } else {
            providerCredit = "LiriQo"
        }

        if let timed = track.timed, !timed.isEmpty {
            // Upstream timing is not trustworthy as-is (zero-filled
            // starts, null ends, out-of-order lines have all been
            // observed), so everything below works on normalized lines.
            let entries = normalizeTimedLines(timed)

            guard !entries.isEmpty else {
                return nil
            }

            var lines: [LyricsLineDto] = []
            var karaokeLines: [KaraokeLineDto] = []
            let hasWordTimedLines = entries.contains { !$0.words.isEmpty }

            for entry in entries {
                lines.append(LyricsLineDto(
                    content: entry.text.lyricsNoteIfEmpty,
                    offsetMs: entry.startMs
                ))

                if !entry.words.isEmpty, !entry.text.isEmpty {
                    let syllables = entry.words.map {
                        KaraokeSyllableDto(
                            text: $0.text,
                            startMs: $0.startMs,
                            endMs: $0.endMs,
                            isPartOfWord: false
                        )
                    }

                    karaokeLines.append(KaraokeLineDto(
                        syllables: syllables.markingWordBoundaries(lineText: entry.text),
                        startMs: entry.startMs,
                        endMs: max(entry.endMs, syllables.last?.endMs ?? entry.endMs)
                    ))
                } else if hasWordTimedLines, !entry.text.isEmpty {
                    // Wordless line inside a word-synced track (an
                    // instrumental break, a backing line): publishing
                    // karaoke without it would leave a hole in the custom
                    // lyrics view, and CustomLyrics' line-synced fill
                    // skips tracks that already have an entry. Fill it
                    // SpicyLyrics Line-style — every word lights up at the
                    // line's start. Pure line tracks publish no karaoke
                    // here at all and keep using that shared fill.
                    let pseudoSyllables = entry.text
                        .split(whereSeparator: { $0.isWhitespace })
                        .map {
                            KaraokeSyllableDto(
                                text: String($0),
                                startMs: entry.startMs,
                                endMs: entry.startMs,
                                isPartOfWord: false
                            )
                        }

                    if !pseudoSyllables.isEmpty {
                        karaokeLines.append(KaraokeLineDto(
                            syllables: pseudoSyllables,
                            startMs: entry.startMs,
                            endMs: entry.endMs
                        ))
                    }
                }
            }

            var dto = LyricsDto(
                lines: lines,
                timeSynced: true,
                romanization: lines.map(\.content).canBeRomanized ? .canBeRomanized : .original,
                providerCredit: providerCredit
            )

            // Translation, when the payload carries one that aligns with
            // certainty: the track's TTML holds translations keyed by the
            // same line keys its timed lines carry (verified live with
            // YOASOBI "アイドル": 74/74 keys covered). A timestamped
            // `translation` string whose timestamps pair with the
            // lines' offsets within tolerance is the only other
            // accepted form.
            if let ttml = track.ttml, !ttml.isEmpty {
                dto.translation = LyricsTranslationVerification.verified(
                    ttmlTranslation(from: ttml, lineKeys: entries.map(\.key)),
                    originalLines: lines.map(\.content)
                )
            }

            if dto.translation == nil, let translationText = track.translation {
                dto.translation = LyricsTranslationVerification.verified(
                    translationFromTimedLrc(translationText, dtoLines: lines),
                    originalLines: lines.map(\.content)
                )
            }

            // Handed to the caller instead of the karaoke store directly,
            // so the result can be cached and replayed as-is.
            var karaoke = karaokeLines.isEmpty ? nil : KaraokeLyricsDto(
                lines: karaokeLines,
                songWriters: [],
                providerCode: track.provider,
                providerName: "LiriQo"
            )

            // A provider-supplied romanization replaces the line text
            // itself (the Genius Romanizations model), so the word
            // karaoke built from the original script no longer matches
            // the body and is dropped — CustomLyrics then rebuilds
            // line-style karaoke from the romanized lines.
            if options.romanization,
               let romanizationText = track.romanization,
               let romanized = romanizedDto(from: dto, romanizationText: romanizationText) {
                dto = romanized
                karaoke = nil
            }

            return (dto: dto, karaoke: karaoke)
        }

        // Tracks that carry only an `lrc` string: parse it into timed
        // lines when it has timestamps, plain lines otherwise.
        if let lrc = track.lrc, !lrc.isEmpty {
            let parsed = Self.parseLrc(lrc)

            if !parsed.timed.isEmpty {
                let lines = parsed.timed.map {
                    LyricsLineDto(content: $0.text.lyricsNoteIfEmpty, offsetMs: $0.startMs)
                }

                var dto = LyricsDto(
                    lines: lines,
                    timeSynced: true,
                    romanization: lines.map(\.content).canBeRomanized ? .canBeRomanized : .original,
                    providerCredit: providerCredit
                )

                if let translationText = track.translation {
                    dto.translation = LyricsTranslationVerification.verified(
                    translationFromTimedLrc(translationText, dtoLines: lines),
                    originalLines: lines.map(\.content)
                )
                }

                if options.romanization,
                   let romanizationText = track.romanization,
                   let romanized = romanizedDto(from: dto, romanizationText: romanizationText) {
                    dto = romanized
                }

                return (dto: dto, karaoke: nil)
            }

            if !parsed.plain.isEmpty {
                return (dto: LyricsDto(
                    lines: parsed.plain.map { LyricsLineDto(content: $0) },
                    timeSynced: false,
                    romanization: parsed.plain.canBeRomanized ? .canBeRomanized : .original,
                    providerCredit: providerCredit
                ), karaoke: nil)
            }
        }

        guard let plainLyrics = track.plain, !plainLyrics.isEmpty else {
            return nil
        }

        let texts = plainLyrics.components(separatedBy: "\n")

        return (dto: LyricsDto(
            lines: texts.map { LyricsLineDto(content: $0) },
            timeSynced: false,
            romanization: texts.canBeRomanized ? .canBeRomanized : .original,
            providerCredit: providerCredit
        ), karaoke: nil)
    }

    /// One LiriQo timed line after normalization, with its TTML line key
    /// and word timings carried along.
    private struct NormalizedTimedLine {
        var text: String
        var startMs: Int
        var endMs: Int
        var key: String?
        var words: [(text: String, startMs: Int, endMs: Int)]
    }

    /// Makes LiriQo's timed data safe to build DTOs from. Upstream
    /// payloads arrive with zero-filled starts (one observed track had
    /// 24 lines all starting at 0), null ends and occasionally
    /// out-of-order lines; fed downstream as-is, that breaks the native
    /// view's seek/highlight assumptions. Following SpicyLyrics'
    /// normalizeMonotonicTiming: sort by start (stable, so equal starts
    /// keep their payload order), clamp line starts to be non-decreasing
    /// with every end at or after its start, then chain the syllables so
    /// no syllable starts before the previous one ends.
    private func normalizeTimedLines(_ timed: [LiriQoTimedLine]) -> [NormalizedTimedLine] {
        var entries: [NormalizedTimedLine] = []

        for line in timed {
            guard let text = line.text else { continue }

            let startMs = max(0, Int(line.start ?? 0))
            let endMs = Int(line.end ?? Double(startMs))

            let words = (line.words ?? []).compactMap { word -> (text: String, startMs: Int, endMs: Int)? in
                guard let wordText = word.text, !wordText.isEmpty else { return nil }

                let wordStartMs = Int(word.start ?? Double(startMs))

                return (text: wordText, startMs: wordStartMs, endMs: Int(word.end ?? Double(wordStartMs)))
            }

            entries.append(NormalizedTimedLine(
                text: text,
                startMs: startMs,
                endMs: endMs,
                key: line.key,
                words: words
            ))
        }

        entries.sort { $0.startMs < $1.startMs }

        var previousStartMs = Int.min
        for index in entries.indices {
            entries[index].startMs = max(entries[index].startMs, previousStartMs)
            entries[index].endMs = max(entries[index].endMs, entries[index].startMs)
            previousStartMs = entries[index].startMs
        }

        var previousSyllableEndMs = Int.min
        for lineIndex in entries.indices {
            for wordIndex in entries[lineIndex].words.indices {
                var word = entries[lineIndex].words[wordIndex]
                word.startMs = max(word.startMs, previousSyllableEndMs)
                word.endMs = max(word.endMs, word.startMs)
                previousSyllableEndMs = word.endMs
                entries[lineIndex].words[wordIndex] = word
            }
        }

        return entries
    }

    /// Extracts the translation embedded in a TTML document (the form
    /// Apple Music payloads carry), aligned by line key: the caller
    /// passes the key of every DTO line in order, and a translation is
    /// returned only when every key resolves — a partial or shifted
    /// translation is never attached.
    private func ttmlTranslation(from ttml: String, lineKeys: [String?]) -> LyricsTranslationDto? {
        let parserDelegate = LyricsTTMLParser()
        let xmlParser = XMLParser(data: Data(ttml.utf8))
        xmlParser.delegate = parserDelegate

        guard xmlParser.parse() else {
            return nil
        }

        return parserDelegate.translation(matchingLineKeys: lineKeys)
    }

    /// Accepts a track's `translation` string only in its timestamped
    /// (LRC) form, and only when alignment is provable: same line count
    /// as the body, unique timestamps, and every body line's offset
    /// present among them. The plain-text form LiriQo currently serves
    /// for NetEase tracks fails this on real songs (米津玄師 "Lemon":
    /// 42 translation lines vs 43 body lines — the untranslated credit
    /// line is simply omitted), so it is not used. The language code is
    /// detected from the text itself rather than guessed.
    /// Accepts a track's `translation` string only in its timestamped
    /// (LRC) form, and only when LyricsTranslationAlignment can pair
    /// it with the body with certainty: same line count, unique
    /// timestamps, and every pair agreeing within a small tolerance —
    /// the translation's centisecond stamps and the body's
    /// word-timing offsets are two roundings of the same performance
    /// and routinely differ by a few milliseconds (measured 0–9ms on
    /// 米津玄師 "Lemon" via qq_portato), so the verbatim-offset rule
    /// this replaces discarded genuine translations over 1ms. The
    /// plain-text form LiriQo currently serves for NetEase tracks
    /// fails the count check on real songs (米津玄師 "Lemon":
    /// 42 translation lines vs 43 body lines — the untranslated credit
    /// line is simply omitted) and carries no timestamps to pair by,
    /// so it is not used. The language code is detected from the text
    /// itself rather than guessed.
    private func translationFromTimedLrc(_ translationText: String, dtoLines: [LyricsLineDto]) -> LyricsTranslationDto? {
        let parsed = Self.parseLrc(translationText)

        guard let lines = LyricsTranslationAlignment.alignedLines(
            translationTimed: parsed.timed,
            bodyOffsetsMs: dtoLines.map(\.offsetMs)
        ) else {
            return nil
        }

        guard let languageCode = NSLinguisticTagger.dominantLanguage(for: lines.joined(separator: "\n")) else {
            return nil
        }

        return LyricsTranslationDto(languageCode: languageCode, lines: lines)
    }

    /// Adopts a provider-supplied romanization the way Genius adopts a
    /// "Genius Romanizations" entry: the romanized text becomes the line
    /// text and the DTO is marked `.romanized`. Only an exact line-count
    /// match is accepted — a romanization whose lines do not correspond
    /// one-to-one with the body is a crash risk (the original project's
    /// issue #452 was exactly that), so any mismatch keeps the local
    /// `.canBeRomanized` / `.original` judgement.
    private func romanizedDto(from dto: LyricsDto, romanizationText: String) -> LyricsDto? {
        let parsed = Self.parseLrc(romanizationText)

        let romanizedLines: [String]

        if !parsed.timed.isEmpty {
            // Timestamped form: pair lines by timestamp, not by
            // position, so the pairing is provable rather than assumed.
            // Duplicate timestamps would make it ambiguous — reject.
            var textByTimestamp: [Int: String] = [:]

            for entry in parsed.timed {
                guard textByTimestamp[entry.startMs] == nil else {
                    return nil
                }

                textByTimestamp[entry.startMs] = entry.text
            }

            guard textByTimestamp.count == dto.lines.count else {
                return nil
            }

            var lines: [String] = []

            for line in dto.lines {
                guard let offsetMs = line.offsetMs, let text = textByTimestamp[offsetMs] else {
                    return nil
                }

                lines.append(text)
            }

            romanizedLines = lines
        } else {
            romanizedLines = parsed.plain
        }

        guard romanizedLines.count == dto.lines.count else {
            return nil
        }

        var romanized = dto
        romanized.lines = zip(dto.lines, romanizedLines).map { line, text in
            var line = line
            line.content = text
            return line
        }
        romanized.romanization = .romanized

        return romanized
    }

    /// Picks the best usable LiriQo candidate. A candidate carrying
    /// the query's own ISRC outranks everything (it is this recording
    /// by definition); then a normalized title+artist match beats a
    /// title-only match beats no match; at equal match quality, word
    /// sync beats line sync beats plain — judged from the payload
    /// itself (timed lines carrying word timings), not from the
    /// server's syncLevel label. Within a full tie of those, the
    /// candidate whose decoded duration sits closest to the query's
    /// wins, so a same-title different edition no longer prevails on
    /// order alone (audit LQ-2; a candidate reporting no duration
    /// ranks below every one that does). Candidates are listed
    /// primary-first and earlier candidates win remaining ties, so
    /// the server's own choice still prevails whenever nothing
    /// outranks it.
    private func bestLiriQoTrack(_ candidates: [LiriQoTrack], query: LyricsSearchQuery, requireTitleMatch: Bool = false) -> LiriQoTrack? {
        let usable = candidates.filter { candidate in
            let hasContent = (candidate.timed?.isEmpty == false) || (candidate.plain?.isEmpty == false)
                || (candidate.lrc?.isEmpty == false)

            guard hasContent else { return false }

            // Verification, on both paths. This used to rank
            // candidates and adopt the best even at match 0 — no
            // title or artist agreement at all — and the ranking's
            // normalization stripped "(Instrumental)"-style
            // descriptors, so the vocal version ranked as a full
            // match for an instrumental track. Either way an
            // unrelated song's lyrics attached (and were saved).
            // The shared check compares version descriptors, so
            // that pair no longer verifies. On the ISRC path the
            // title check additionally guards against the query's
            // ISRC itself being another track's (see buildDto):
            // an ISRC match alone is circular then, and the title
            // is the one identity the wrong track cannot fake.
            guard LyricsMatchVerification.titlesMatch(
                queryTitle: query.title, candidateTitle: candidate.title ?? "") else {
                return false
            }

            let artistMatches = LyricsMatchVerification.artistsMatch(
                queryArtist: query.primaryArtist, candidateArtist: candidate.artist ?? "")
            // A candidate that reports no artist can still be this
            // recording when its ISRC is the query's own; with an
            // artist reported, it must agree.
            let artistMissingButIsrcMatches = (candidate.artist ?? "").isEmpty
                && query.isrc != nil && !(query.isrc?.isEmpty ?? true)
                && candidate.isrc?.caseInsensitiveCompare(query.isrc ?? "") == .orderedSame
            // ISRC equality plus the title match above is identity
            // enough when the artist name is localized on one side
            // (レディー・ガガ vs Lady Gaga): Shallow's 10655-byte
            // LiriQo answer was discarded here (device log
            // 2026-12-14).
            let isrcMatches = query.isrc != nil && !(query.isrc?.isEmpty ?? true)
                && candidate.isrc?.caseInsensitiveCompare(query.isrc ?? "") == .orderedSame
            guard artistMatches || artistMissingButIsrcMatches || isrcMatches else { return false }

            return LyricsMatchVerification.durationsCompatible(
                querySeconds: query.durationSeconds,
                candidateSeconds: (candidate.duration ?? 0) > 0 ? candidate.duration : nil)
        }

        func rank(of track: LiriQoTrack, index: Int) -> (Int, Int, Int, Double, Int) {
            let isrcMatch: Int
            if let wantedIsrc = query.isrc, !wantedIsrc.isEmpty,
               let candidateIsrc = track.isrc, !candidateIsrc.isEmpty,
               candidateIsrc.caseInsensitiveCompare(wantedIsrc) == .orderedSame {
                isrcMatch = 1
            } else {
                isrcMatch = 0
            }

            // Every usable candidate already verifies (see the
            // filter above); the match term stays so ranking among
            // verified candidates is unchanged in shape.
            let titleMatches = LyricsMatchVerification.titlesMatch(
                queryTitle: query.title, candidateTitle: track.title ?? "")
            let artistMatches = LyricsMatchVerification.artistsMatch(
                queryArtist: query.primaryArtist, candidateArtist: track.artist ?? "")
            let match = titleMatches && artistMatches ? 2 : (titleMatches ? 1 : 0)

            let sync: Int
            if let timed = track.timed, !timed.isEmpty {
                sync = timed.contains { $0.words?.isEmpty == false } ? 2 : 1
            } else if let lrc = track.lrc, !lrc.isEmpty, !Self.parseLrc(lrc).timed.isEmpty {
                sync = 1
            } else {
                sync = 0
            }

            // A reported duration of 0 is an upstream placeholder, not
            // a measurement (measured in real responses), so it counts
            // as unreported.
            let durationScore: Double
            if let queryDuration = query.durationSeconds,
               let candidateDuration = track.duration, candidateDuration > 0 {
                durationScore = -abs(candidateDuration - Double(queryDuration))
            } else {
                durationScore = -1_000_000_000
            }

            return (isrcMatch, match, sync, durationScore, -index)
        }

        return usable.enumerated().max { lhs, rhs in
            rank(of: lhs.element, index: lhs.offset) < rank(of: rhs.element, index: rhs.offset)
        }?.element
    }

    /// Parses a raw LRC string into timed lines and plain lines. Metadata
    /// tags ([ti:], [ar:], [al:], [by:], [length:], …) are dropped, as are
    /// empty lines. A line with at least one [mm:ss.xx] timestamp counts
    /// as timed (first timestamp wins); any other text line is plain.
    static func parseLrc(_ lrc: String) -> (timed: [(startMs: Int, text: String)], plain: [String]) {
        var timed: [(startMs: Int, text: String)] = []
        var plain: [String] = []

        guard let timestampRegex = try? NSRegularExpression(
            pattern: "\\[(\\d+):(\\d+(?:\\.\\d+)?)\\]"
        ) else {
            return (timed, plain)
        }

        for rawLine in lrc.components(separatedBy: "\n") {
            let line = rawLine.trimmingCharacters(in: .whitespaces)

            guard !line.isEmpty else { continue }

            let matches = timestampRegex.matches(in: line, range: line.range)

            if let first = matches.first,
               let minuteRange = Range(first.range(at: 1), in: line),
               let secondsRange = Range(first.range(at: 2), in: line),
               let minute = Int(line[minuteRange]),
               let seconds = Double(line[secondsRange]) {
                let text = timestampRegex
                    .stringByReplacingMatches(in: line, range: line.range, withTemplate: "")
                    .trimmingCharacters(in: .whitespaces)

                if !text.isEmpty {
                    timed.append((startMs: minute * 60 * 1000 + Int(seconds * 1000), text: text))
                }

                continue
            }

            // Metadata tag line: [key:value] with a non-numeric key.
            if line.hasPrefix("["), line.contains(":") {
                continue
            }

            plain.append(line)
        }

        return (timed, plain)
    }
}

/// A LiriQo failure that may succeed on a later attempt (rate limit,
/// server error, or an API error field of unknown definiteness). Kept
/// distinct from `LyricsError.noSuchSong` — a definitive "no lyrics" —
/// because only the latter may be recorded in the session cache.
private enum LiriQoTransientError: Error {
    case transient
}
