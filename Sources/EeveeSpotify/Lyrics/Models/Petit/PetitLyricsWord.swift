import Foundation

struct PetitLyricsWord: Codable {
    var starttime: Int
    /// Word-sync donor fields (overnight analysis B): a wordsSynced response's word element also carries the
    /// word's end time, its character count, and its text.
    var endtime: Int?
    var chanum: Int?
    var wordstring: String?
}
