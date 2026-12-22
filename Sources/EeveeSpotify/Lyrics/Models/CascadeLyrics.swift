import Foundation

// F2 (cascade design §4.2): the component model the lyrics cascade merges
// over. Existing `LyricsDto` / `KaraokeLyricsDto` remain the per-source
// result shapes; `CascadeLyrics` sits above them and tracks, per
// component, what is present and where it came from.
//
// Nothing in this file is wired into delivery yet: the cascade job and
// the settings that enable it arrive in F3. Until then the merge engine
// is reachable only from the host tests, which is how the cascade stays
// off by default (design §4.9: the `lyricsCascade` setting defaults to
// disabled, and F2 adds no setting at all).

/// The three components a lyrics payload is decomposed into for the
/// cascade (design §4.2). Translation and romanization are deliberately
/// NOT components in v1 (U8): they travel as attributes of the text
/// component, following whichever source supplied the text.
enum LyricsComponentKind: String, CaseIterable {
    case text
    case lineSync
    case wordSync
}

/// A lyrics source as the cascade sees it: every selectable
/// `LyricsSource` plus the official Spotify response, which is not a
/// selectable source but is the cascade's permanent base. This is an
/// internal identifier only — the persisted `LyricsSource` raw values
/// are untouched (design §4.2, N1).
enum LyricsSourceID: Equatable, Hashable, CustomStringConvertible {
    case spotifyOfficial
    case genius
    case lrclib
    case petit
    case spicylyrics
    case lrcRed
    case liriQo
    case unison
    case amll
    case netease
    case lrcmux
    case kugou

    init(_ source: LyricsSource) {
        switch source {
        case .notReplaced: self = .spotifyOfficial
        case .genius: self = .genius
        case .lrclib: self = .lrclib
        case .petit: self = .petit
        case .spicylyrics: self = .spicylyrics
        case .lrcRed: self = .lrcRed
        case .liriQo: self = .liriQo
        case .unison: self = .unison
        case .amll: self = .amll
        case .netease: self = .netease
        case .lrcmux: self = .lrcmux
        case .kugou: self = .kugou
        }
    }

    var description: String {
        switch self {
        case .spotifyOfficial: return "Spotify (official)"
        case .genius: return "Genius"
        case .lrclib: return "LRCLIB"
        case .petit: return "PetitLyrics"
        case .spicylyrics: return "SpicyLyrics"
        case .lrcRed: return "lrc.red"
        case .liriQo: return "LiriQo"
        case .unison: return "Unison"
        case .amll: return "AMLL TTML DB"
        case .netease: return "NetEase"
        case .lrcmux: return "lrcmux"
        case .kugou: return "KuGou"
        }
    }
}

/// Where one adopted component came from (design §4.2). `note` carries
/// the alignment evidence for adopted sync components, e.g.
/// "aligned: 45/45 lines, max re-anchor shift 4ms".
struct ComponentProvenance {
    var source: LyricsSourceID
    var fetchedAt: Date
    var note: String?
}

/// One line of the text component: the line text and, when the lineSync
/// component is present, the line's start offset.
struct CascadeLine {
    var content: String
    var offsetMs: Int?
}

/// The merged lyrics for one track: the text/lineSync axis (which
/// channel A delivers as official-format data) and the wordSync axis
/// (which channel B delivers to the karaoke view), with per-component
/// provenance. Colors are NOT part of this value — they are a separate
/// axis decided at delivery time by the shared color rule (design
/// §4.2/§4.8, implemented in F1).
struct CascadeLyrics {
    var trackId: String
    var lines: [CascadeLine] = []
    var lineSynced: Bool = false
    var wordSync: KaraokeLyricsDto?
    /// Attributes of the text component (U8: not independent
    /// components). They follow the text's source and are replaced
    /// wholesale when a candidate becomes the new base.
    var translation: LyricsTranslationDto?
    var romanization: LyricsRomanizationStatus = .original
    var provenance: [LyricsComponentKind: ComponentProvenance] = [:]
    /// Provider names for display credit, text source first (design
    /// §4.2/§4.13). Completions append their provider when it is not
    /// already credited.
    var credits: [String] = []

    /// The text component is present when at least one line carries
    /// non-blank content (§4.3's definition, applied to every source).
    var hasText: Bool {
        provenance[.text] != nil
            && lines.contains { !$0.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    /// The lineSync component is present when the merged lines carry a
    /// valid offset for every line: the same validity shape the
    /// official completeness check uses (§4.3 — non-negative,
    /// monotonically non-decreasing, at least one positive offset on
    /// multi-line lyrics).
    var hasLineSync: Bool {
        guard lineSynced, provenance[.lineSync] != nil else { return false }
        let offsets = lines.map { $0.offsetMs }
        guard offsets.allSatisfy({ $0 != nil && $0! >= 0 }) else { return false }
        let values = offsets.map { $0! }
        guard zip(values, values.dropFirst()).allSatisfy({ $0 <= $1 }) else { return false }
        return values.count <= 1 || values.contains { $0 > 0 }
    }

    /// The wordSync component is present only when real syllable timing
    /// was adopted. The pseudo syllables channel B derives from line
    /// sync alone (`KaraokeLyricsDto.lineSynced(from:)`) never set this
    /// (design §4.2).
    var hasWordSync: Bool {
        provenance[.wordSync] != nil && wordSync.map { !$0.lines.isEmpty } == true
    }

    var isComplete: Bool { hasText && hasLineSync && hasWordSync }

    func missingComponents() -> [LyricsComponentKind] {
        var missing: [LyricsComponentKind] = []
        if !hasText { missing.append(.text) }
        if !hasLineSync { missing.append(.lineSync) }
        if !hasWordSync { missing.append(.wordSync) }
        return missing
    }
}

/// One source's raw fetch result, as the F3 cascade job collects them
/// (design §4.7: results are stored per source, unmerged, until the
/// official response arrives). A nil `dto`/`karaoke` means that source
/// produced nothing usable; failures are recorded by the job, not here
/// — to the merger a failed source is simply a source with no
/// components.
struct CascadeCandidate {
    var source: LyricsSourceID
    var fetchedAt: Date
    var dto: LyricsDto?
    var karaoke: KaraokeLyricsDto?

    init(source: LyricsSourceID, fetchedAt: Date, dto: LyricsDto?, karaoke: KaraokeLyricsDto?) {
        self.source = source
        self.fetchedAt = fetchedAt
        self.dto = dto
        self.karaoke = karaoke
    }
}

/// Line-text normalization for alignment checks (design §4.4): the
/// fingerprint recipe `LyricsMatchVerification` uses — lowercased,
/// apostrophes removed, words split on non-alphanumerics and rejoined
/// with single spaces. Case, whitespace and punctuation differences
/// between sources are absorbed; wording differences are not.
enum CascadeLyricsText {
    static func normalized(_ value: String) -> String {
        value
            .lowercased()
            .replacingOccurrences(of: "'", with: "")
            .replacingOccurrences(of: "\u{2018}", with: "")
            .replacingOccurrences(of: "\u{2019}", with: "")
            .replacingOccurrences(of: "`", with: "")
            .replacingOccurrences(of: "\u{00B4}", with: "")
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    static func isBlank(_ value: String) -> Bool {
        value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}
