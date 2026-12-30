import Foundation

// Spotify shares this defaults domain. Never enumerate it or accept keys from a backup as destinations.
struct SettingsBackup {
    let encodedOptions: [String: Decodable.Type]

    private let booleans = [
        "darkPopUps", "debugLoggingEnabled", "trueShuffleEnabled", "overwriteConfiguration",
        "iconNamePrettify", "cleanShareLinks", "localPlaylistDownloadEnabled", "eeveeRoundedArtwork",
        "eeveeAmoled", "eeveeBlockRatingPrompts", "eeveeBlockTelemetry", "eeveeHideJam",
        "PixieOfflineLyricsEnabled", "PixieShareAsFile", "hasShownCommonIssuesTip"
    ]
    private let integers = ["patchType", "lyricsSource", "eeveeAccent", "eeveeAppearanceMode"]
    private let strings = ["spicyLyricsApiKey", "PixieExportFormat", "EeveeSelectedAppIconName"]
    private let flags = "eeveeFlagOverrides"

    private var keys: Set<String> {
        Set(booleans + integers + strings + [flags]).union(encodedOptions.keys)
    }

    func export(from defaults: UserDefaults) throws -> Data {
        var settings = [String: Any]()
        for key in keys {
            guard let value = defaults.object(forKey: key) else { continue }
            if encodedOptions[key] != nil {
                guard let data = value as? Data else { throw CocoaError(.coderInvalidValue) }
                settings[key] = try JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed)
            } else {
                settings[key] = value
            }
        }
        let data = try JSONSerialization.data(withJSONObject: [
            "format": "EeveeSpotify.settings", "version": 1, "settings": settings
        ], options: [.prettyPrinted, .sortedKeys])
        _ = try decode(data)
        return data
    }

    struct Restore {
        fileprivate let keys: Set<String>
        fileprivate let settings: [String: Any]

        var iconName: String? { settings["EeveeSelectedAppIconName"] as? String }

        func apply(to defaults: UserDefaults) {
            for key in keys {
                defaults.set(settings[key], forKey: key)
            }
        }
    }

    func decode(_ data: Data) throws -> Restore {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              root["format"] as? String == "EeveeSpotify.settings",
              let version = root["version"] as? NSNumber, CFGetTypeID(version) != CFBooleanGetTypeID(),
              version == 1, let settings = root["settings"] as? [String: Any],
              keys.isSuperset(of: settings.keys) else { throw CocoaError(.coderReadCorrupt) }

        var result = [String: Any]()
        for (key, value) in settings {
            let json = try JSONSerialization.data(withJSONObject: value, options: .fragmentsAllowed)
            if let type = encodedOptions[key] {
                _ = try JSONDecoder().decode(type, from: json)
                result[key] = json
            } else if key == flags {
                guard let entries = value as? [String: Any],
                      entries.values.allSatisfy({ $0 is String || $0 is NSNumber }) else {
                    throw CocoaError(.coderReadCorrupt)
                }
                result[key] = entries
            } else if booleans.contains(key) {
                result[key] = try JSONDecoder().decode(Bool.self, from: json)
            } else if integers.contains(key) {
                result[key] = try JSONDecoder().decode(Int.self, from: json)
            } else {
                result[key] = try JSONDecoder().decode(String.self, from: json)
            }
        }
        return Restore(keys: keys, settings: result)
    }
}
