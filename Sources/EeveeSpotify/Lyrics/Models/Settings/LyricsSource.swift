import Foundation

enum LyricsSource: Int, CaseIterable, CustomStringConvertible {
    // Raw values are persisted in UserDefaults; keep them stable.
    // 6 was the combined lrcRedLiriQo source, retired when lrc.red and
    // LiriQo became separate sources (7 and 8 below). A stored 6 no
    // longer resolves to a case, so it falls back to the default source
    // (see LyricsSource+UserDefaults); the value must not be reused.
    case genius = 0
    case lrclib = 1
    case petit = 3
    case notReplaced = 4
    case spicylyrics = 5
    case lrcRed = 7
    case liriQo = 8

    public static var allCases: [LyricsSource] {
        return [.spicylyrics, .lrclib, .lrcRed, .liriQo, .genius, .petit]
    }

    var description: String {
        switch self {
        case .genius:       return "Genius"
        case .lrclib:       return "LRCLIB"
        case .petit:        return "PetitLyrics"
        case .notReplaced:  return "Spotify"
        case .spicylyrics:  return "SpicyLyrics"
        case .lrcRed:       return "lrc.red"
        case .liriQo:       return "LiriQo"
        }
    }

    var isReplacingLyrics: Bool { self != .notReplaced }

    /// The custom lyrics view needs time-synced lyrics; Genius only
    /// has plain text. The official (notReplaced) source counts:
    /// official pass-through publishes its line timing to the
    /// karaoke store (publishOfficialKaraokeLyrics), so the custom
    /// view has something to show without a replacing source.
    var supportsCustomLyricsView: Bool { self != .genius }

    /// Whether this source searches by title/artist and therefore
    /// must not be asked without them. SpicyLyrics is keyed by the
    /// Spotify track ID and needs no metadata; every other source
    /// searches a catalogue by name, and an empty query returns
    /// arbitrary hits that no verification can tie to the track —
    /// how an instrumental (or any track whose metadata resolution
    /// failed) could be served, and saved with, an unrelated song's
    /// lyrics. Callers fail the fetch instead of searching blind.
    var needsMetadata: Bool { isReplacingLyrics && self != .spicylyrics }

    static var defaultSource: LyricsSource {
        .spicylyrics
    }
}
