import Foundation

extension UserDefaults {
    @UserDefault(
        key: "lyricsCascade",
        defaultValue: LyricsCascadeOptions.defaultValue
    )
    static var lyricsCascade

    /// Which configuration produced (or would produce) the lyrics for
    /// the current mode (design §4.9): with the cascade on, the
    /// cascade's own fingerprint — the single-source selection is not
    /// in effect and must not leak into result identity (U2). With it
    /// off, the existing single-source identity (selected source plus
    /// the Genius fallback switch, which is part of what a fetch
    /// produces). F4 wires this into the offline passKey; F3 uses it
    /// to key cascade jobs and their memo.
    static var lyricsModeFingerprint: String {
        let cascade = lyricsCascade
        if cascade.enabled {
            return cascade.fingerprint
        }
        return "single/\(lyricsSource.rawValue)/geniusFallback/\(lyricsOptions.geniusFallback)"
    }

    /// Whether the custom lyrics (karaoke) view may be offered for the
    /// current track (design §4.15): the existing rule keys on the
    /// selected source, but with the cascade on there is no selected
    /// source in effect — the merged result's components decide
    /// instead, so the source gate opens and the store's contents
    /// govern. With the cascade off this is exactly the existing rule.
    static var customLyricsViewSourceAllowed: Bool {
        lyricsCascade.enabled || lyricsSource.supportsCustomLyricsView
    }
}
