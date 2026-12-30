import Foundation

struct PetitSong: Codable {
    var lyricsId: Int
    var title: String
    /// The song's artist credit. The search response carries it (the model never decoded it), and it is
    /// required to verify the returned song against the query before its lyrics are served.
    var artist: String?
    /// The recording's ISRC, carried by the search response.
    var isrc: String?
    /// The recording's duration in milliseconds, carried by the search response.
    var duration: Double?
    var availableLyricsType: PetitLyricsType
    var lyricsType: PetitLyricsType
    var lyricsData: String
}
