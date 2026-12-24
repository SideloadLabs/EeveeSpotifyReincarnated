import Foundation

/// How far ahead of the playing track the cascade prefetch reaches
/// (design §4.14, decision U9): the window size and the per-distance
/// fetch depth are defined per preset, so the user trades access
/// volume against hit rate without having to think in distances.
/// The default is `.standard` (Plan A). `.off` disables prefetch
/// entirely — the §4.6 track-change start still applies.
enum CascadePrefetchPreset: String, Codable, Hashable, CaseIterable {
    case off
    case modest
    case standard
    case aggressive
}

/// The cascade's own settings (design §4.9, decisions U2/U3): whether
/// the cascade walk runs at all, and which sources take part in which
/// order below the official lyrics. Deliberately separate from
/// `UserDefaults.lyricsSource`: while the cascade is on, the
/// single-source selection does not apply (and is not rewritten — it
/// comes back untouched when the cascade is turned off), and while it
/// is off this value is never consulted.
struct LyricsCascadeOptions: Codable, Hashable {
    var enabled: Bool
    /// Participating sources as `LyricsSource` raw values, in adoption
    /// order (rank 1 first). Sources not listed do not participate.
    var orderedSources: [Int]
    /// Prefetch depth preset (§4.14, U9). Defaulted so configurations
    /// stored before F3.5 (which have no such key) decode with the
    /// Plan A default instead of falling back to the whole default
    /// value — see the custom decoder below.
    var prefetchPreset: CascadePrefetchPreset = .standard

    /// U3: the cascade is opt-in. The initial order is the design's
    /// capability order (§4.9): SpicyLyrics, Unison, AMLL TTML DB, lrc.red,
    /// LiriQo, LRCLIB, NetEase, PetitLyrics, Genius — every source participates.
    static let defaultValue = LyricsCascadeOptions(
        enabled: false,
        orderedSources: [
            LyricsSource.spicylyrics, .unison, .amll, .lrcRed, .liriQo,
            .lrclib, .lrcmux, .netease, .kugou, .petit, .genius
        ].map(\.rawValue)
    )

    /// The participating sources, resolved from the stored raw values.
    /// Unresolvable values (including `notReplaced`, which is not a
    /// cascade source) and duplicates are dropped, order preserved.
    var sources: [LyricsSource] {
        var seen = Set<LyricsSource>()
        return orderedSources.compactMap { rawValue in
            guard let source = LyricsSource(rawValue: rawValue),
                  source.isReplacingLyrics,
                  seen.insert(source).inserted else { return nil }
            return source
        }
    }

    /// Identity of this configuration, for the mode fingerprint
    /// (§4.9): two configurations with the same fingerprint are
    /// interchangeable for saved-result and in-flight-job validity.
    var fingerprint: String {
        "cascade/\(enabled ? "on" : "off")/\(orderedSources.map(String.init).joined(separator: ","))/prefetch/\(prefetchPreset.rawValue)"
    }

    // MARK: - Settings UI editing (over the display rows)

    /// Every source in display order: participants first, in cascade
    /// order, then the remaining sources in the picker's order. The
    /// settings list shows all of them; only participants are stored.
    var displayRows: [LyricsSource] {
        let participating = sources
        return participating + LyricsSource.allCases.filter { !participating.contains($0) }
    }

    mutating func setSource(_ source: LyricsSource, included: Bool) {
        var current = sources
        if included {
            if !current.contains(source) { current.append(source) }
        } else {
            current.removeAll { $0 == source }
        }
        orderedSources = current.map(\.rawValue)
    }

    /// Reorders the display rows (drag in the settings list). Only the
    /// relative order of the participating sources is written back —
    /// moving a non-participating row does not include it.
    mutating func moveDisplayRows(fromOffsets source: IndexSet, toOffset destination: Int) {
        let participating = Set(sources)
        var rows = displayRows
        // The List .onMove semantics, spelled out: lift the picked
        // rows out, then insert them at the destination adjusted for
        // what was removed before it.
        let moving = source.sorted().map { rows[$0] }
        let adjustedDestination = destination - source.count { $0 < destination }
        for index in source.sorted(by: >) { rows.remove(at: index) }
        rows.insert(contentsOf: moving, at: adjustedDestination)
        orderedSources = rows.filter { participating.contains($0) }.map(\.rawValue)
    }
}

extension LyricsCascadeOptions {
    private enum CodingKeys: String, CodingKey {
        case enabled, orderedSources, prefetchPreset
    }

    /// Tolerant decoding: values stored before F3.5 have no
    /// `prefetchPreset` key, and the @UserDefault wrapper falls back
    /// to the *whole* default value when decoding fails — which would
    /// silently discard the user's source order. A missing preset
    /// therefore decodes as the Plan A default (U9).
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try container.decode(Bool.self, forKey: .enabled)
        orderedSources = try container.decode([Int].self, forKey: .orderedSources)
        // Decode the preset as a raw string first (audit S2): an
        // unknown value — e.g. a preset added by a newer build and
        // read after a downgrade — must fall back to the default
        // preset alone, not fail the whole value and silently reset
        // `enabled` and the user's source order with it.
        if let rawPreset = try container.decodeIfPresent(String.self, forKey: .prefetchPreset) {
            prefetchPreset = CascadePrefetchPreset(rawValue: rawPreset) ?? .standard
        } else {
            prefetchPreset = .standard
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(enabled, forKey: .enabled)
        try container.encode(orderedSources, forKey: .orderedSources)
        try container.encode(prefetchPreset, forKey: .prefetchPreset)
    }
}
