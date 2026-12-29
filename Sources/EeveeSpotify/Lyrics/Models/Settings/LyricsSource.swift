import Foundation

enum LyricsSource: Int, CaseIterable, CustomStringConvertible {
    // Raw values are persisted in UserDefaults; keep them stable. 6 was the combined lrcRedLiriQo source,
    // retired when lrc.red and LiriQo became separate sources (7 and 8 below).
    case genius = 0
    case lrclib = 1
    case petit = 3
    case notReplaced = 4
    case spicylyrics = 5
    case lrcRed = 7
    case liriQo = 8
    case unison = 9
    case amll = 10
    case netease = 11
    case lrcmux = 12
    case kugou = 13

    public static var allCases: [LyricsSource] {
        return [.spicylyrics, .unison, .amll, .lrclib, .lrcRed, .liriQo, .lrcmux, .netease, .kugou, .genius, .petit]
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
        case .unison:       return "Unison"
        case .amll:         return "AMLL TTML DB"
        case .netease:      return "NetEase"
        case .lrcmux:       return "lrcmux"
        case .kugou:        return "KuGou"
        }
    }

    var isReplacingLyrics: Bool { self != .notReplaced }

    /// The custom lyrics view needs time-synced lyrics; Genius only has plain text.
    var supportsCustomLyricsView: Bool { self != .genius }

    /// Whether this source searches by title/artist and therefore must not be asked without them.
    var needsMetadata: Bool { isReplacingLyrics && self != .spicylyrics && self != .amll }

    static var defaultSource: LyricsSource {
        .spicylyrics
    }
}
