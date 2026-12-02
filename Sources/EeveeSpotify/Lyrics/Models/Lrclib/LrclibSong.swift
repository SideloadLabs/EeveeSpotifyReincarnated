import Foundation

struct LrclibSong: Decodable {
    var name: String
    /// The record's artist credit and duration, decoded so a returned
    /// record can be verified against the query before its lyrics are
    /// served (see LrclibLyricsRepository.getRecord). Optional only
    /// because a mirror that omits them must fail verification, not
    /// decoding.
    var artistName: String?
    var duration: Double?
    var plainLyrics: String?
    var syncedLyrics: String?
    var instrumental: Bool
}