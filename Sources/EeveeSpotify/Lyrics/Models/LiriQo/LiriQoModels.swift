import Foundation

/// LiriQo's `/v1/lyrics` response. The top-level `metadata` is the
/// server's own resolution of the query (title/artist/album/duration
/// and the recording's ISRC); it was never decoded before, and
/// neither were the candidates' `duration` / `isrc` — so candidate
/// choice could not tell same-title editions apart, and no ISRC
/// could be learned from the one response that carries it
/// (source-capability audit LQ-2).
struct LiriQoLyricsResponse: Decodable {
    var error: String?
    var count: Int?
    var metadata: LiriQoMetadata?
    var primary: LiriQoTrack?
    var tracks: [LiriQoTrack]?
}

struct LiriQoMetadata: Decodable {
    var title: String?
    var artist: String?
    var album: String?
    var duration: Double?
    var isrc: String?
}

struct LiriQoTrack: Decodable {
    var provider: String?
    var upstreamProvider: String?
    var syncLevel: String?
    var title: String?
    var artist: String?
    /// The candidate's own duration (seconds) and ISRC, when its
    /// upstream reports them — measured to vary across candidates of
    /// one response (211 / 213 / 0 / absent), which is exactly the
    /// edition signal candidate choice now uses.
    var duration: Double?
    var isrc: String?
    var plain: String?
    var timed: [LiriQoTimedLine]?
    /// Some providers (notably Apple Music via LiriQo) ship lyrics only as
    /// a raw LRC string instead of `plain`/`timed` — observed live with
    /// Koruru "Our Memories", whose primary track carries nothing else.
    var lrc: String?
    /// The source TTML document, when the upstream provides one (Apple
    /// Music does). Its embedded translations are keyed by the same line
    /// keys the `timed` lines carry, which is what makes them safely
    /// alignable — see ttmlTranslation(from:lineKeys:).
    var ttml: String?
    /// Provider-supplied translation text (NetEase's tlyric, via LiriQo).
    /// Observed live as untimed plain text whose line count differs from
    /// the body, which cannot be aligned safely; only a timestamped form
    /// is ever used — see translationFromTimedLrc(_:dtoLines:).
    var translation: String?
    /// Provider-supplied romanization text (e.g. a romalrc). Adopted
    /// only on an exact line-count match — see romanizedDto(from:...).
    var romanization: String?
}

struct LiriQoTimedLine: Decodable {
    var text: String?
    // Times are absolute milliseconds. They arrive as integers, but are
    // decoded as Double so a fractional value from any upstream provider
    // cannot fail the whole response.
    var start: Double?
    var end: Double?
    var words: [LiriQoWord]?
    var isInstrumental: Bool?
    /// Line key ("L1", "L2", ...) matching the `for` attributes of the
    /// translations embedded in the track's TTML, when present.
    var key: String?
}

struct LiriQoWord: Decodable {
    var text: String?
    var start: Double?
    var end: Double?
}
