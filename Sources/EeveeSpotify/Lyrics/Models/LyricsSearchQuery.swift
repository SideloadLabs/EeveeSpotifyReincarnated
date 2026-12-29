import Foundation

struct LyricsSearchQuery: Hashable {
    var title: String
    var primaryArtist: String
    var spotifyTrackId: String
    /// The track's duration in seconds, when the resolution step that supplied the metadata carried one (the
    /// now-playing information or the Web API's `duration_ms`).
    var durationSeconds: Int? = nil
    /// The recording's ISRC, when a resolution step supplied one.
    var isrc: String? = nil
}

