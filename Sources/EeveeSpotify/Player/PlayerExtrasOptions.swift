import Foundation

enum PlayerDoubleTap: String, Codable, CaseIterable {
    case off, seek, skip
}

struct PlayerExtrasOptions: Codable, Equatable {
    var doubleTap = PlayerDoubleTap.off
    var threeZones = true
    var haptics = false
    /// Optional so settings saved before it still decode; nil means on.
    var motion: Bool?

    /// Live motion around the player: the mini player reacts to touch like Liquid Glass and
    /// morphs into the player.
    var liveMotion: Bool {
        get { motion ?? true }
        set { motion = newValue }
    }
}

extension UserDefaults {
    @UserDefault(key: "eeveePlayerExtrasOptions", defaultValue: PlayerExtrasOptions())
    static var playerExtrasOptions
}
