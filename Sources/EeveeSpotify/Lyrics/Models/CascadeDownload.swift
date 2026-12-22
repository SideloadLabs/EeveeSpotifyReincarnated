import Foundation

// F4 (cascade design §4.10): the download-time cascade. At download
// time the cascade is resolved once and the confirmed result is what
// gets saved; offline playback then uses the saved result as-is — no
// walk, and not even a re-merge of saved components.
//
// The walk here differs from the playback job (§4.7) on purpose, as
// the design prescribes: downloads run on a background serial worker,
// so the walk is serial too and respects each source's own fetch
// budget (LiriQo's ~40s included) instead of the playback deadlines.
// The per-track cap below keeps one slow track from stalling the
// queue: a walk cut short by the cap still saves what it has, with
// the shortfall recorded in the entry's provenance.

extension LyricsSourceID {
    /// The identifier a source is recorded by in a saved entry's
    /// provenance summary. Matches the naming the old fork's saved
    /// data used, so provenance stays readable across generations.
    var storageKey: String {
        switch self {
        case .spotifyOfficial: return "official"
        case .genius: return "genius"
        case .lrclib: return "lrclib"
        case .petit: return "petit"
        case .spicylyrics: return "spicylyrics"
        case .lrcRed: return "lrcRed"
        case .liriQo: return "liriQo"
        case .unison: return "unison"
        case .amll: return "amll"
        case .netease: return "netease"
        case .lrcmux: return "lrcmux"
        case .kugou: return "kugou"
        }
    }
}

/// The one read every cascade serve path shares (design §4.10):
/// the confirmed result already saved for this track under the
/// current configuration's fingerprint. The download walk's
/// short-circuit, the downloader's skip check, the plugin path and
/// offline playback all resolve through here, so a saved result is
/// used exactly as saved — never re-walked, never re-merged — and a
/// result saved under another configuration (or the other mode) is
/// never mistaken for it.
///
/// When the caller knows the recording's ISRC, the result saved
/// under the recording's ISRC identity is preferred over the
/// track-keyed one: the ISRC names one recording, so the confirmed
/// result is the same whichever of the recording's track IDs is
/// asking. The fingerprint check is unchanged — identity decides
/// WHERE the result lives, the fingerprint decides WHETHER it may
/// be served under the current configuration.
enum CascadeOffline {
    static func savedEntry(store: OfflineLyricsStore, trackId: String, isrc: String? = nil,
                           options: LyricsOptions, fingerprint: String) -> OfflineLyricsStore.Entry? {
        store.cascadeEntry(trackId: trackId, isrc: isrc, options: options, fingerprint: fingerprint)
    }

    /// Whether a saved cascade entry was cut short before the walk
    /// completed (audit D4). Playback serves such an entry as-is,
    /// but the download paths must not short-circuit on it: a
    /// re-download re-walks and overwrites with whatever it can
    /// gather then.
    static func isIncomplete(_ entry: OfflineLyricsStore.Entry) -> Bool {
        entry.provenance?["incomplete"] != nil
    }

    /// Which of the configured sources may take part in a download
    /// walk, given whether track metadata could be resolved (audit
    /// A-5). Every participating source but SpicyLyrics searches by
    /// title/artist; when metadata resolution fails, the walk used
    /// to abort wholesale and even SpicyLyrics — which searches by
    /// track id alone — was never asked, so a track whose metadata
    /// could not be resolved got no offline lyrics at all while
    /// playback (which fails per source) could still serve it. The
    /// metadata-free sources now still walk; the caller surfaces
    /// the metadata error when nothing walkable remains.
    static func walkSources(configured: [LyricsSource], metadataResolved: Bool) -> [LyricsSource] {
        if metadataResolved { return configured }
        return configured.filter { $0 == .spicylyrics }
    }

    /// Whether saving the merged result over an existing entry is
    /// an upgrade (audit A-7): the merged result holds a component
    /// kind the entry lacks, or a component whose new source ranks
    /// HIGHER in the cascade order than the saved component's
    /// source, or the saved entry was an interrupted walk's partial
    /// result. The previous check compared only the SET of
    /// component kinds, so once an entry held all three kinds it
    /// could never be refreshed — a word sync first saved from a
    /// low-ranked source stayed in the offline entry forever, even
    /// after playback adopted the same component from a higher
    /// source, and offline playback diverged from online.
    static func isUpgrade(savedProvenance: [String: String], merged: CascadeLyrics,
                          order: [LyricsSourceID]) -> Bool {
        if savedProvenance["incomplete"] != nil { return true }
        func rank(of source: LyricsSourceID?) -> Int {
            guard let source else { return Int.max }
            if source == .spotifyOfficial { return -1 }
            return order.firstIndex(of: source) ?? Int.max
        }
        let knownSources: [LyricsSourceID] = [.spotifyOfficial, .genius, .lrclib, .petit, .spicylyrics, .lrcRed, .liriQo, .unison, .amll, .netease, .lrcmux, .kugou]
        for (kind, provenance) in merged.provenance {
            guard let savedKey = savedProvenance[kind.rawValue] else { return true }
            let savedSource = knownSources.first { $0.storageKey == savedKey }
            if rank(of: provenance.source) < rank(of: savedSource) { return true }
        }
        return false
    }
}

/// The serial download walk over the cascade's source list. Fetching
/// is injected, so the walk itself is pure orchestration: sources are
/// asked in adoption order, each answer is merged over the growing
/// base before the next is asked, and the walk stops as soon as every
/// component is present (design N5 — nothing is fetched for a
/// component that is already filled). A rate-limit error stops the
/// walk outright, keeping the existing rule that a provider cooldown
/// must not start another provider; any other failure is recorded
/// per source and the walk moves on.
struct CascadeDownloadWalk {
    /// Per-track cap for one walk (design §4.10's ~60s guideline).
    var budget: TimeInterval = 60
    var isRateLimitError: (Error) -> Bool
    var now: () -> Date
    var fetch: (LyricsSource, LyricsSearchQuery) throws -> CascadeCandidate

    struct Outcome {
        var merged: CascadeLyrics
        /// Per-source failures, in walk order. A failed source is a
        /// source with no components; the walk continues past it.
        var failures: [(source: LyricsSource, error: Error)] = []
        /// The walk was cut short — budget, rate limit, or
        /// cancellation — while components were still missing. What
        /// was gathered is still saved, with the missing components
        /// recorded in the provenance (§4.10); a later download may
        /// complete and overwrite it.
        var incomplete: Bool = false
        /// The error that stopped the walk, when a provider rate
        /// limit ended it before any text was gathered.
        var rateLimitError: Error?
    }

    func run(trackId: String, base: CascadeLyrics, sources: [LyricsSource],
             query: LyricsSearchQuery, isCancelled: () -> Bool) -> Outcome {
        var outcome = Outcome(merged: base)
        let started = now()
        for source in sources {
            if outcome.merged.isComplete { break }
            if isCancelled() {
                // A cancelled walk is an interrupted walk (audit
                // D4): what it gathered is saved as incomplete, so
                // a later download re-walks instead of treating the
                // partial result as the confirmed cascade.
                outcome.incomplete = !outcome.merged.isComplete
                break
            }
            if now().timeIntervalSince(started) > budget {
                outcome.incomplete = !outcome.merged.isComplete
                break
            }
            do {
                let candidate = try fetch(source, query)
                outcome.merged = CascadeMerger.merge(base: outcome.merged, candidates: [candidate])
            } catch {
                outcome.failures.append((source: source, error: error))
                if isRateLimitError(error) {
                    // The 429 stop is an interruption too (audit
                    // D4): without the marker the partial entry was
                    // indistinguishable from a completed walk, and
                    // no re-download ever filled the gap.
                    outcome.incomplete = !outcome.merged.isComplete
                    outcome.rateLimitError = error
                    break
                }
            }
        }
        return outcome
    }
}

/// What a confirmed cascade result is saved as (design §4.10): the
/// merged lyrics in the two existing channels — a `LyricsDto` the
/// caller turns into the channel-A payload, and the channel-B karaoke
/// payload — plus the header fields and the provenance summary the
/// version 2 entry records. Building this is kept free of the
/// protobuf serialization so it can be exercised on the host; the
/// caller performs the same final steps `offlineEntry` performs for
/// a single provider's answer.
struct CascadeOfflineMaterial {
    var dto: LyricsDto
    var karaoke: KaraokeLyricsDto?
    var romanized: Bool
    var provenance: [String: String]

    /// The provenance summary a version 2 entry stores: one storage
    /// key per adopted component, and — when the walk was cut short —
    /// the components that were still missing under "incomplete".
    static func provenanceSummary(for merged: CascadeLyrics, incomplete: Bool) -> [String: String] {
        var summary: [String: String] = [:]
        for (kind, provenance) in merged.provenance {
            summary[kind.rawValue] = provenance.source.storageKey
        }
        if incomplete {
            summary["incomplete"] = merged.missingComponents().map(\.rawValue).joined(separator: ",")
        }
        return summary
    }

    /// Mirrors `offlineEntry`'s treatment of a provider's answer:
    /// the text is romanized at save time when the options ask for it
    /// and the text's source offers it, and the custom view's lyrics
    /// are the adopted word sync, or the line-synced fill over the
    /// text as fetched (never over the romanized text).
    static func make(from merged: CascadeLyrics, options: LyricsOptions, incomplete: Bool) -> CascadeOfflineMaterial {
        var dto = merged.toLyricsDto()
        let romanize = options.romanization && dto.romanization == .canBeRomanized
        let japanese = romanize && LyricsRomanization.prefersJapaneseReadings(dto.lines.lazy.map(\.content))
        if romanize {
            dto.lines = dto.lines.map { line in
                LyricsLineDto(content: LyricsRomanization.romanizeLine(line.content, japanese: japanese),
                              offsetMs: line.offsetMs.map { Int(Int32(clamping: $0)) })
            }
            dto.romanization = .romanized
        }
        return CascadeOfflineMaterial(
            dto: dto,
            karaoke: merged.karaokeForChannelB(),
            romanized: dto.romanization == .romanized,
            provenance: provenanceSummary(for: merged, incomplete: incomplete)
        )
    }
}
