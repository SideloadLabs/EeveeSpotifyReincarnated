import Darwin
import Foundation
import SwiftUI
import EeveeSpotifyC

class BundleHelper {
    private let bundleName = "EeveeSpotify"
    
    // Make properties optional to prevent init crash
    private var bundle: Bundle?
    private var enBundle: Bundle?
    
    static let shared = BundleHelper()

    static func tweakDirectoryPath() -> String? {
        var info = Dl_info()
        let sym = unsafeBitCast(BundleHelper.self as AnyObject, to: UnsafeRawPointer.self)
        guard dladdr(sym, &info) != 0, let fname = info.dli_fname else { return nil }
        let dylibPath = String(cString: fname)
        return (dylibPath as NSString).deletingLastPathComponent
    }
    
    private init() {
        // Try locating in main bundle first
        if let path = Bundle.main.path(forResource: bundleName, ofType: "bundle"),
           let b = Bundle(path: path) {
            self.bundle = b
            eeveeLog("[EeveeSpotify] Loaded bundle from main bundle: \(path)")
        }
        // Then try alongside EeveeSpotify.dylib (e.g. LiveContainer Tweaks folder)
        else if let dir = Self.tweakDirectoryPath(),
                let b = Bundle(path: (dir as NSString).appendingPathComponent("\(bundleName).bundle")) {
            self.bundle = b
            eeveeLog("[EeveeSpotify] Loaded bundle alongside dylib: \(b.bundlePath)")
        }
        // If not found, try locating in file system (jailbreak path)
        else {
            let jbPath = EeveeJBRootPath("/Library/Application Support/\(bundleName).bundle")
            if let b = Bundle(path: jbPath) {
                self.bundle = b
                eeveeLog("[EeveeSpotify] Loaded bundle from filesystem: \(jbPath)")
            } else {
                eeveeLog("[EeveeSpotify] ERROR: Could not find EeveeSpotify.bundle!")
                self.bundle = nil
            }
        }
        
        // Load English localization if available
        if let b = self.bundle, let enPath = b.path(forResource: "en", ofType: "lproj"),
           let enB = Bundle(path: enPath) {
            self.enBundle = enB
        } else {
            eeveeLog("[EeveeSpotify] WARNING: Could not load en.lproj from bundle")
            self.enBundle = nil
        }
    }
    
    func uiImage(_ name: String) -> UIImage? {
        guard let bundle = self.bundle else { return nil }
        
        if let path = bundle.path(forResource: name, ofType: "png") {
            return UIImage(contentsOfFile: path)
        }
        return nil
    }
    
    func localizedString(_ key: String) -> String {
        guard let bundle = self.bundle else { return key }

        let value = bundle.localizedString(forKey: key, value: "No translation", table: nil)
        
        if value != "No translation" {
            return value
        }
        
        let fallback = enBundle?.localizedString(forKey: key, value: nil, table: nil) ?? key
        // An IPA that ships an older strings bundle than the dylib still gets readable text for new keys.
        return fallback == key ? (Self.builtInStrings[key] ?? key) : fallback
    }

    private static let builtInStrings: [String: String] = [
        "manage_downloads": "Manage downloads",
        "manage_downloads_subtitle": "Pixie offline downloads",
        // Cascade settings (F3/F3.5): kept in step with en.lproj so an IPA shipping an older strings bundle
        // still shows readable labels instead of raw keys (audit S3).
        "lyrics_cascade_section": "Lyrics Cascade",
        "lyrics_cascade_enabled": "Enable Cascade",
        "lyrics_cascade_prefetch_preset": "Prefetch Depth",
        "lyrics_cascade_prefetch_off": "Off",
        "lyrics_cascade_prefetch_modest": "Modest (next 5 tracks)",
        "lyrics_cascade_prefetch_standard": "Standard (next 10 tracks)",
        "lyrics_cascade_prefetch_aggressive": "Aggressive (next 20 tracks)",
        "lyrics_cascade_footer": "Spotify's official lyrics always come first. The cascade fills in only what they lack — line timing or word timing — from the sources below, in order.",
        "lyrics_cascade_enabled_footer": "While the cascade is on, the single-source settings above don't apply. Each source below is only asked for what the ones above it couldn't provide.",
        "features_search": "Search features",
        "settings_search": "Search settings",
    ]
    
    func resolveConfiguration() throws -> ResolveConfiguration {
        let spotifyVersion = Bundle.main.object(
            forInfoDictionaryKey: "CFBundleShortVersionString"
        ) as? String ?? ""
        let resourceName = BundledConfigurationPolicy.resourceName(for: spotifyVersion)

        guard let bundle = self.bundle,
              let url = bundle.url(forResource: resourceName, withExtension: "bnk") else {
            throw NSError(domain: "EeveeSpotify", code: 404, userInfo: [NSLocalizedDescriptionKey: "Configuration not found"])
        }

        writeDebugLog("[CONFIG] Using \(resourceName).bnk for Spotify \(spotifyVersion)")
        
        return try ResolveConfiguration(
            serializedBytes: try Data(contentsOf: url)
        )
    }
}
