import Foundation

struct PetitSong: Codable {
    var lyricsId: Int
    var title: String
    /// The song's artist credit. The search response carries it (the
    /// model never decoded it), and it is required to verify the
    /// returned song against the query before its lyrics are served —
    /// see PetitLyricsRepository. Optional only so a response without
    /// it fails verification instead of decoding.
    var artist: String?
    /// The recording's ISRC, carried by the search response. It is
    /// what a `key_isrc` lookup is verified against: an answer whose
    /// ISRC equals the query's names the same recording, so it may be
    /// adopted without the title/artist match the text search needs.
    var isrc: String?
    /// The recording's duration in milliseconds, carried by the
    /// search response. The model never decoded it, so verification
    /// was title+artist only (source-capability audit PT-2); it is
    /// compared against the query's duration when both are known.
    var duration: Double?
    var availableLyricsType: PetitLyricsType
    var lyricsType: PetitLyricsType
    var lyricsData: String
}
