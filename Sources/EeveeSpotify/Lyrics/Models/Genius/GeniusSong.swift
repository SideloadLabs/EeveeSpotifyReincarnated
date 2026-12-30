import Foundation

struct GeniusSong: Decodable {
    var lyrics: GeniusLyrics
    var language: String
    /// The song's own title and artist credit, decoded so the fetched record can be verified against the
    /// query before its lyrics are served (see GeniusLyricsRepository.getLyrics).
    var title: String?
    var artistNames: String?
    /// Genius's own edition links: the original, its translations and its romanization as sibling song
    /// records, each with its language and lyrics state.
    var translationSongs: [GeniusTranslationSong]?
}

/// One entry of a song's `translation_songs`: a sibling edition of
/// the same song in another language (or its romanization).
struct GeniusTranslationSong: Decodable {
    var id: Int
    var language: String?
    var lyricsState: String?
    var title: String?
}
