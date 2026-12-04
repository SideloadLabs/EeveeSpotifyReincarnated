import Foundation

struct LyricsSearchQuery: Hashable {
    var title: String
    var primaryArtist: String
    var spotifyTrackId: String
    /// The track's duration in seconds, when the resolution step that
    /// supplied the metadata carried one (currently only the Web API
    /// step — its response has `duration_ms`). It is a search input:
    /// LRCLIB's signature matching treats it as crucial (it only
    /// serves a record whose duration matches within ±2 seconds), and
    /// the acceptance checks (LyricsMatchVerification) compare
    /// returned records against it. It comes from an ID-keyed
    /// response for this exact track, so it is certainly this
    /// track's own duration.
    var durationSeconds: Int? = nil
}

