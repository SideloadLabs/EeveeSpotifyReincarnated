import Foundation

let suite = "SettingsBackupTests-\(UUID())"
let defaults = UserDefaults(suiteName: suite)!
defer { defaults.removePersistentDomain(forName: suite) }

let backup = SettingsBackup(encodedOptions: ["eeveeHomeHiddenShelfTitles": [String].self])
let titles = ["Podcasts"]
defaults.set(try JSONEncoder().encode(titles), forKey: "eeveeHomeHiddenShelfTitles")
defaults.set(false, forKey: "darkPopUps")
defaults.set(["custom": true], forKey: "eeveeFlagOverrides")
defaults.set("private", forKey: "spotifyAccount")
defaults.set("cached", forKey: "eeveeCachedCustomizeData")

let data = try backup.export(from: defaults)
var root = try JSONSerialization.jsonObject(with: data) as! [String: Any]
let settings = root["settings"] as! [String: Any]
precondition(Set(settings.keys) == ["darkPopUps", "eeveeHomeHiddenShelfTitles", "eeveeFlagOverrides"])
precondition(settings["eeveeHomeHiddenShelfTitles"] as? [String] == titles)

defaults.set(true, forKey: "darkPopUps")
defaults.set(42, forKey: "eeveeAccent")
defaults.removeObject(forKey: "eeveeHomeHiddenShelfTitles")
for bad in [["spotifyAccount": "changed"], ["eeveeHomeHiddenShelfTitles": 10], ["darkPopUps": "false"]] as [[String: Any]] {
    root["settings"] = settings.merging(bad) { _, rhs in rhs }
    do {
        try backup.decode(JSONSerialization.data(withJSONObject: root)).apply(to: defaults)
        fatalError("Invalid backup accepted")
    } catch {
        precondition(defaults.bool(forKey: "darkPopUps") && defaults.integer(forKey: "eeveeAccent") == 42)
    }
}

try backup.decode(data).apply(to: defaults)
precondition(defaults.object(forKey: "darkPopUps") as? Bool == false)
precondition(defaults.object(forKey: "eeveeAccent") == nil)
let restored = try JSONDecoder().decode([String].self, from: defaults.data(forKey: "eeveeHomeHiddenShelfTitles")!)
precondition(restored == titles && defaults.dictionary(forKey: "eeveeFlagOverrides")?["custom"] as? Bool == true)
precondition(defaults.string(forKey: "spotifyAccount") == "private")
precondition(defaults.string(forKey: "eeveeCachedCustomizeData") == "cached")
