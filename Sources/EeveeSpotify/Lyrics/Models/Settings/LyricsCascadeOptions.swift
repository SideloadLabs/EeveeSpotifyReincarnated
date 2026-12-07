import Foundation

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

    /// U3: the cascade is opt-in. The initial order is the design's
    /// capability order (§4.9): SpicyLyrics, lrc.red, LiriQo, LRCLIB,
    /// PetitLyrics, Genius — every source participates.
    static let defaultValue = LyricsCascadeOptions(
        enabled: false,
        orderedSources: [
            LyricsSource.spicylyrics, .lrcRed, .liriQo,
            .lrclib, .petit, .genius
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
        "cascade/\(enabled ? "on" : "off")/\(orderedSources.map(String.init).joined(separator: ","))"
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
