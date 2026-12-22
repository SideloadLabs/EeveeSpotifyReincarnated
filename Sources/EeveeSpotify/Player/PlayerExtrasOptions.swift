import Foundation

enum PlayerDoubleTap: String, Codable, CaseIterable {
    case off, seek, skip
}

struct PlayerExtrasOptions: Codable, Equatable {
    var doubleTap = PlayerDoubleTap.off
    var threeZones = true
    var haptics = false
    /// Spotify's easter egg knob for the progress bar (asset name) or one of the user's own
    /// pictures ("custom:<id>"); nil keeps the usual one.
    var progressThumb: String?
    /// Optional so settings saved before them still decode; nil means on.
    var lockArtwork: Bool?
    var lockLift: Bool?
    var lockRim: Bool?

    /// Full-screen animated cover on the Lock Screen for songs without a Canvas.
    var lockScreenArtwork: Bool {
        get { lockArtwork ?? true }
        set { lockArtwork = newValue }
    }

    /// The cover's main subject is lifted off and floats above the background.
    var lockScreenLift: Bool {
        get { lockLift ?? true }
        set { lockLift = newValue }
    }

    /// A faint rim in the cover's colour around the lifted subject.
    var lockScreenRim: Bool {
        get { lockRim ?? true }
        set { lockRim = newValue }
    }

    /// Optional so settings saved before it still decode; nil means on.
    var motion: Bool?

    /// Live motion around the player: the mini player answers touches like Liquid Glass.
    var liveMotion: Bool {
        get { motion ?? true }
        set { motion = newValue }
    }
}

extension UserDefaults {
    @UserDefault(key: "eeveePlayerExtrasOptions", defaultValue: PlayerExtrasOptions())
    static var playerExtrasOptions
}
