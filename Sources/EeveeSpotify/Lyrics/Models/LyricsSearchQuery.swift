import Foundation

struct LyricsSearchQuery: Hashable {
    var title: String
    var primaryArtist: String
    var spotifyTrackId: String
    /// The track's duration in seconds, when the resolution step that
    /// supplied the metadata carried one (the now-playing information or
    /// the Web API's `duration_ms`). It is a search input:
    /// LRCLIB's signature matching treats it as crucial (it only
    /// serves a record whose duration matches within ±2 seconds), and
    /// the acceptance checks (LyricsMatchVerification) compare
    /// returned records against it. It is only taken together with
    /// the title and artist, or from a source that names the same title.
    var durationSeconds: Int? = nil
    /// The recording's ISRC, when a resolution step supplied one. It
    /// comes only from ID-keyed answers for this exact track (the Web
    /// API's `external_ids`, the capture filled from one, or a provider
    /// response for this track — see `learnCapturedTrackIsrc`), so it
    /// names this recording, never a merely similar one. Providers
    /// that can look a recording up by ISRC (PetitLyrics' `key_isrc`,
    /// lrc.red's canonical `/s/<ISRC>` form, LiriQo's `isrc=`) prefer
    /// it over title search, whose failure modes (featuring credits,
    /// apostrophes, same-title editions) it bypasses entirely. Absent
    /// on most resolutions; every consumer falls back to the title
    /// search it replaces, so a track without one behaves as before.
    var isrc: String? = nil
}

