import Foundation

// F4 (cascade design §4.10): the download-time cascade. At download time the cascade is resolved once and the
// confirmed result is what gets saved; offline playback then uses the saved result as-is — no walk.

extension LyricsSourceID {
    /// The identifier a source is recorded by in a saved entry's provenance summary. Matches the naming the
    /// old fork's saved data used, so provenance stays readable across generations.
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

/// The one read every cascade serve path shares (design §4.10): the confirmed result already saved for this
/// track under the current configuration's fingerprint.
enum CascadeOffline {
    static func savedEntry(store: OfflineLyricsStore, trackId: String, isrc: String? = nil,
                           options: LyricsOptions, fingerprint: String) -> OfflineLyricsStore.Entry? {
        store.cascadeEntry(trackId: trackId, isrc: isrc, options: options, fingerprint: fingerprint)
    }

    /// Whether a saved cascade entry was cut short before the walk completed (audit D4).
    static func isIncomplete(_ entry: OfflineLyricsStore.Entry) -> Bool {
        entry.provenance?["incomplete"] != nil
    }

    /// Which of the configured sources may take part in a download walk, given whether track metadata could
    /// be resolved (audit A-5).
    static func walkSources(configured: [LyricsSource], metadataResolved: Bool) -> [LyricsSource] {
        if metadataResolved { return configured }
        return configured.filter { $0 == .spicylyrics }
    }

    /// Whether saving the merged result over an existing entry is an upgrade (audit A-7): the merged result
    /// holds a component kind the entry lacks.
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

/// The serial download walk over the cascade's source list.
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
        /// The walk was cut short — budget, rate limit, or cancellation — while components were still
        /// missing.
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
                // A cancelled walk is an interrupted walk (audit D4): what it gathered is saved as
                // incomplete, so a later download re-walks instead of treating the partial result.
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
                    // The 429 stop is an interruption too (audit D4): without the marker the partial entry
                    // was indistinguishable from a completed walk, and no re-download ever filled the gap.
                    outcome.incomplete = !outcome.merged.isComplete
                    outcome.rateLimitError = error
                    break
                }
            }
        }
        return outcome
    }
}

/// What a confirmed cascade result is saved as (design §4.10): the merged lyrics in the two existing channels
/// — a `LyricsDto` the caller turns into the channel-A payload, and the channel-B karaoke payload.
struct CascadeOfflineMaterial {
    var dto: LyricsDto
    var karaoke: KaraokeLyricsDto?
    var romanized: Bool
    var provenance: [String: String]

    /// The provenance summary a version 2 entry stores: one storage key per adopted component, and — when the
    /// walk was cut short — the components that were still missing under "incomplete".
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

    /// Mirrors `offlineEntry`'s treatment of a provider's answer: the text is romanized at save time when the
    /// options ask for it and the text's source offers.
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
