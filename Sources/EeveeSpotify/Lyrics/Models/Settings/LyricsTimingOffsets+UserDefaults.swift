import Foundation

extension UserDefaults {
    @UserDefault(
        key: "lyricsTimingOffsets",
        defaultValue: LyricsTimingOffsets()
    )
    static var lyricsTimingOffsets

    /// Master switch for the lyrics timing correction (overlay buttons and the global/per-track offsets).
    @UserDefault(
        key: "lyricsTimingEnabled",
        defaultValue: true
    )
    static var lyricsTimingEnabled
}
