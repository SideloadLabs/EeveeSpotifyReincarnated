import Foundation

/// lrc.red's search response: the hits for one page plus the token
/// that fetches the next one (`after=<next>`, the form the site's own
/// documentation gives: "The `next` value of one page fetches the
/// following one" — verified live, page 2 of a Bohemian Rhapsody
/// search answers `after=p24` with a fresh `next: p48`).
struct LrcRedSearchResponse: Decodable {
    struct Hit: Decodable {
        var isrc: String?
        var title: String?
        var artist: String?
        var album: String?
        var duration: Double?
    }

    var hits: [Hit]?
    var next: String?
}

struct LrcRedTrackResponse: Decodable {
    struct Files: Decodable {
        var ttml: String?
        var lrc: String?
        var lyricsfile: String?
    }

    var isrc: String?
    var title: String?
    var artist: String?
    var sync: String?
    var lines: Int?
    var songwriters: [String]?
    var files: Files?
}

/// The ranking core of lrc.red hit selection, kept free of the
/// repository's text normalization so it can be exercised on a host:
/// the repository classifies each hit (2 = normalized title+artist
/// match, 1 = title-only match, 0 = neither) and this picks within
/// the best class present. Without a query duration the best class's
/// first hit wins — the historical behaviour. With one, the class
/// member whose decoded duration sits closest to it wins: a search
/// page routinely lists several editions of a song (a cappella mix,
/// live, remaster) whose normalized titles tie, and picking the
/// first of them grabbed another edition's ISRC (audit LR-1,
/// measured on Bohemian Rhapsody). Returns nil when no hit matches
/// at all, leaving the caller's unverified-first-hit fallback.
enum LrcRedHitSelection {
    static func bestIndex(classes: [Int], durations: [Double?], durationSeconds: Int?) -> Int? {
        guard let bestClass = classes.max(), bestClass > 0 else {
            return nil
        }

        let inClass = classes.indices.filter { classes[$0] == bestClass }

        if let durationSeconds {
            let withDuration = inClass.filter { durations[$0] != nil }

            if !withDuration.isEmpty {
                return withDuration.min {
                    abs(durations[$0]! - Double(durationSeconds)) < abs(durations[$1]! - Double(durationSeconds))
                }
            }
        }

        return inClass.first
    }
}
