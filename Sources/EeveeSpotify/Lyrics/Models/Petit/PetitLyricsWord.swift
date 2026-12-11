import Foundation

struct PetitLyricsWord: Codable {
    var starttime: Int
    /// Word-sync donor fields (overnight analysis B): a wordsSynced
    /// response's word element also carries the word's end time, its
    /// character count, and its text. All three are optional so
    /// responses in the older shape (starttime only) keep decoding —
    /// such records simply cannot act as word-sync donors.
    var endtime: Int?
    var chanum: Int?
    var wordstring: String?
}
