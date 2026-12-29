import Foundation

extension UserDefaults {
    @UserDefault(
        key: "lyricsCascade",
        defaultValue: LyricsCascadeOptions.defaultValue
    )
    static var lyricsCascade

    /// Which configuration produced (or would produce) the lyrics for the current mode (design §4.9): with
    /// the cascade on, the cascade's own fingerprint.
    static var lyricsModeFingerprint: String {
        let cascade = lyricsCascade
        if cascade.enabled {
            return cascade.fingerprint
        }
        return "single/\(lyricsSource.rawValue)/geniusFallback/\(lyricsOptions.geniusFallback)"
    }

    /// Whether the custom lyrics (karaoke) view may be offered for the current track (design §4.15): the
    /// existing rule keys on the selected source.
    static var customLyricsViewSourceAllowed: Bool {
        lyricsCascade.enabled || lyricsSource.supportsCustomLyricsView
    }
}
