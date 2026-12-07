import Orion
import EeveeSpotifyC
import UIKit
import Foundation
import ObjectiveC.runtime

func writeDebugLog(_ message: String) {
    EeveeLog.write("[EeveeSpotify] " + message)
}

// Kept in the environment so Orion reinits in the same process don't restart the 30s auth window.
let tweakInitTime: Date = {
    if let existing = getenv("EEVEE_BOOT_TIME"),
       let interval = Double(String(cString: existing)) {
        return Date(timeIntervalSince1970: interval)
    }
    let now = Date()
    setenv("EEVEE_BOOT_TIME", "\(now.timeIntervalSince1970)", 1)
    return now
}()

func exitApplication() {
    UIControl().sendAction(#selector(URLSessionTask.suspend), to: UIApplication.shared, for: nil)
    Timer.scheduledTimer(withTimeInterval: 0.2, repeats: false) { _ in
        exit(EXIT_SUCCESS)
    }
}

// Split so bootstrap patching survives UI hooks breaking on a given Spotify build.
struct PremiumBootstrapGroup: HookGroup { }
struct SpotifySessionResponsesGroup: HookGroup { }
struct PremiumUIHooksGroup: HookGroup { }

struct BasePremiumPatchingGroup: HookGroup { }

struct IOS14PremiumPatchingGroup: HookGroup { }
struct NonIOS14PremiumPatchingGroup: HookGroup { }
struct IOS14And15PremiumPatchingGroup: HookGroup { }
struct V91PremiumPatchingGroup: HookGroup { }
struct LatestPremiumPatchingGroup: HookGroup { }

// Early 9.1.x builds dropped the offline helper; newer ones bring it back.
func activateV91ServerSidedReminderIfAvailable() {
    guard ContentOffliningUIHelperImplementationModernHook.isAvailable else {
        writeDebugLog("[INIT] Server-sided download reminder unavailable on this 9.1.x build")
        return
    }

    LatestPremiumPatchingGroup().activate()
    writeDebugLog("[INIT] Activated server-sided download reminder for 9.1.x")
}

func activatePremiumPatchingGroup() {
    BasePremiumPatchingGroup().activate()
    
    if EeveeSpotify.hookTarget == .lastAvailableiOS14 {
        IOS14PremiumPatchingGroup().activate()
    }
    else if EeveeSpotify.hookTarget == .v91 {
        NonIOS14PremiumPatchingGroup().activate()
        activateStatefulPlayerCaptureIfAvailable()
        activateV91ServerSidedReminderIfAvailable()
        // Removed in 9.1.28; hooking a missing method is fatal.
        let trackRowsSel = Selector(("initWithViewURI:onDemandSet:onDemandTrialService:trackRowsEnabled:productState:"))
        if UIView.instancesRespond(to: trackRowsSel) {
            V91PremiumPatchingGroup().activate()
        }
    }
    else {
        NonIOS14PremiumPatchingGroup().activate()
        activateStatefulPlayerCaptureIfAvailable()
        
        if EeveeSpotify.hookTarget == .lastAvailableiOS15 {
            IOS14And15PremiumPatchingGroup().activate()
        }
        else {
            LatestPremiumPatchingGroup().activate()
        }
    }
}

// MARK: - Session protection activation
func activateSessionLogoutProtection(minimal: Bool) {
    func log(_ msg: String) {
        eeveeLog("[EeveeSpotify][SessionProtect] %@", msg)
    }

    @inline(__always)
    func classHasInstanceMethod(_ cls: AnyClass, _ sel: Selector) -> Bool {
        return class_getInstanceMethod(cls, sel) != nil
    }

    if minimal {
        if let cls = NSClassFromString("NSURLSessionTask"), classHasInstanceMethod(cls, #selector(URLSessionTask.resume)) {
            SessionLogoutNetworkHookGroup().activate()
            log("Activated URLSessionTask hooks (minimal)")
        } else {
            log("Skipped URLSessionTask hooks (missing selector)")
        }
        return
    }

    if let cls = NSClassFromString("SPTAuthSessionImplementation") {
        let required: [Selector] = [
            Selector(("logout")),
            Selector(("logoutWithReason:")),
            Selector(("callSessionDidLogoutOnDelegateWithReason:")),
            Selector(("logWillLogoutEventWithLogoutReason:")),
            Selector(("destroy")),
        ]
        let ok = required.allSatisfy { classHasInstanceMethod(cls, $0) }
        if ok {
            SessionLogoutAuthHookGroup().activate()
            log("Activated auth hooks")
        } else {
            log("Skipped auth hooks (missing selector)")
        }
    } else {
        log("Skipped auth hooks (missing class SPTAuthSessionImplementation)")
    }

    if let cls = NSClassFromString("_TtC24Connectivity_SessionImpl18SessionServiceImpl") {
        let required: [Selector] = [
            Selector(("automatedLogoutThenLogin")),
            Selector(("userInitiatedLogout")),
            Selector(("sessionDidLogout:withReason:")),
        ]
        let ok = required.allSatisfy { classHasInstanceMethod(cls, $0) }
        if ok {
            SessionLogoutConnectivityHookGroup().activate()
            log("Activated connectivity hooks")
        } else {
            log("Skipped connectivity hooks (missing selector)")
        }
    } else {
        log("Skipped connectivity hooks (missing class SessionServiceImpl)")
    }

    if let cls = NSClassFromString("ARTWebSocketTransport") {
        let required: [Selector] = [
            Selector(("webSocket:didReceiveMessage:")),
            Selector(("webSocket:didFailWithError:")),
        ]
        let ok = required.allSatisfy { classHasInstanceMethod(cls, $0) }
        if ok {
            SessionLogoutAblyHookGroup().activate()
            log("Activated Ably hooks")
        } else {
            log("Skipped Ably hooks (missing selector)")
        }
    } else {
        log("Skipped Ably hooks (missing class ARTWebSocketTransport)")
    }

    if let cls = NSClassFromString("NSURLSessionTask"), classHasInstanceMethod(cls, #selector(URLSessionTask.resume)) {
        SessionLogoutNetworkHookGroup().activate()
        log("Activated URLSessionTask hooks")
    } else {
        log("Skipped URLSessionTask hooks (missing selector)")
    }
}

// MARK: - Bootstrap breadcrumbs
@inline(__always)
func eeveeBreadcrumb(_ label: String) {
    let path = NSTemporaryDirectory() + "eeveespotify_boot.txt"
    let ts = Date().description
    let line = "[\(ts)] \(label)\n"
    if let data = line.data(using: .utf8) {
        if FileManager.default.fileExists(atPath: path), let h = FileHandle(forWritingAtPath: path) {
            h.seekToEndOfFile(); h.write(data); try? h.close()
        } else {
            try? data.write(to: URL(fileURLWithPath: path))
        }
    }
}

@inline(__always)
func eeveeEnvFlag(_ name: String) -> Bool {
    guard let v = getenv(name) else { return false }
    let s = String(cString: v).lowercased()
    return s == "1" || s == "true" || s == "yes" || s == "y"
}

// Swift global initialization runs once, even if Orion reinitializes the tweak.
// The main queue runs after dylib constructors, avoiding a false startup failure
// when Pixie is initialized after Eevee in the same process.
private let pixieStartupLog: Void = {
    DispatchQueue.main.async {
        writeDebugLog("[INIT] \(EeveePixieStartupSummary())")
    }
}()

struct EeveeSpotify: Tweak {
    static let version = "7.5.1"
    static let buildNumber = "1"
    static let spotifyVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
    static let repoSlug = GeneratedConfig.repoSlug
    
    static var hookTarget: VersionHookTarget {
        let version = spotifyVersion
        
        eeveeLog("[EeveeSpotify] Detected Spotify version: \(version)")
        
        return VersionHookTarget.forSpotifyVersion(version)
    }
    
    // MARK: - Non-fatal hook error handling
    // Orion's default fatalErrors on any failed hook, including DefaultGroup hooks activated before init().
    static func handleError(_ error: OrionHookError) {
        let description = error.description
        eeveeLog("[EeveeSpotify][OrionError] Hook activation failed (non-fatal): %@", description)
        writeDebugLog("[ORION ERROR] \(description)")
        eeveeBreadcrumb("Orion hook activation failed (continuing): \(description)")
    }

    init() {
        eeveeBreadcrumb("Tweak init() entered")
        _ = pixieStartupLog
        // A stale flag cancels the next bootstrap and hangs the splash screen.
        UserDefaults.hasPatchedBootstrap = false

        if eeveeEnvFlag("EEVEE_DISABLE_ALL") {
            eeveeBreadcrumb("EEVEE_DISABLE_ALL=1 -> returning without hooks")
            return
        }

        // Local-only premium force; independent of patching, so premium UI survives everything else being off.
        activateEeveePremiumForce()

        // Must run before Spotify issues its first attributes request, which it
        // does within a second of launch.
        activateNebulaAttributes()

        activateTelemetryBlock()
        activateTheme()
        activateLiquidGlass()
        activatePlayerGestures()
        activatePlayerHaptics()
        activateSpeedPitch()
        activateHomeDeclutter()
        activateGlassCustomTabs()
        activateHomeGradient()
        activateArtistHides()
        activatePlaylistHides()
        if UserDefaults.patchType.isPatching,
           NSClassFromString(LocalPlaylistDownloadHeaderHook.targetName) != nil {
            LocalPlaylistDownloadGroup().activate()
        }
        HideJam.activate()
        NativeOfflineLyrics.shared.start()
        EeveeOfflineLyricsDownloader.shared.start()
        if UserDefaults.experimentsOptions.showInstagramDestination {
            RemoteFlags.shared.force(InstagramShareFlags.all, by: "Instagram")
        }
        if pixieCompanionPresent {
            // The server may hide Offline Backup's switch (Settings → Offline access). Only the row is shown,
            // the switch stays the user's.
            RemoteFlags.shared.force(["ios-feature-settings.enable_offline_listening_toggle": true], by: "Pixie")
            // Spotify's own "Manage downloads" (album/playlist "..." menu → devices screen) sends the native
            // AddDownload/RemoveDownload with a device, so Pixie needs nothing extra once the entry is shown.
            // Flags only: a Spotify build without them reads none of these keys and nothing changes.
            RemoteFlags.shared.force([
                "ios-feature-remotedownloads-ui.enable_remote_downloads": true,
                "ios-feature-remotedownloads-offline2.enable_manager": true,
                "ios-feature-remotedownloads-offline2.enable_all_devices": true,
            ], by: "Pixie remote downloads")
        }
        activateRemoteFlags()
        activateRatingPromptBlock()

        activateEeveeCrossfadeForce()
        activateEeveeAdBlockerExtended()
        activateUpsellPopupBlocker()
        activateUpsellServiceBlocker()
        activateClientMessagingPlatformBlocker()

        if NSClassFromString("HUBViewModelBuilderImplementation") != nil {
            AdBlockerGroup().activate()
            eeveeLog("[EeveeSpotify] AdBlockerGroup activated")
        }

        // UIPasteboard.general is a private subclass whose setters bypass the base-class hooks.
        PasteboardConcreteSwizzler.install()

        // Full protection crashes some 9.1.x builds.
        if EeveeSpotify.hookTarget == .v91 {
            activateSessionLogoutProtection(minimal: true)
        } else {
            activateSessionLogoutProtection(minimal: false)
        }

        let spotifyBuild = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
        let iosVersion = UIDevice.current.systemVersion
        let deviceModel = UIDevice.current.model

        writeDebugLog("=== EeveeSpotify \(EeveeSpotify.version) (build \(EeveeSpotify.buildNumber)) starting ===")
        writeDebugLog("[INIT] Spotify: \(EeveeSpotify.spotifyVersion) (build \(spotifyBuild))")
        writeDebugLog("[INIT] iOS: \(iosVersion), Device: \(deviceModel)")
        writeDebugLog("[INIT] Hook target: \(EeveeSpotify.hookTarget)")
        writeDebugLog("[INIT] Patch type: \(UserDefaults.patchType)")
        writeDebugLog("[INIT] Lyrics source: \(UserDefaults.lyricsSource)")
        writeDebugLog("[INIT] tweakInitTime: \(tweakInitTime)")

        activateCarPlayCrashFix()
        activatePixieAuthenticationCapture()

        let hookTargets: [(String, String)] = [
            ("SPTAuthSessionImplementation", "SPTAuthSession"),
            ("_TtC24Connectivity_SessionImpl18SessionServiceImpl", "SessionServiceImpl"),
            ("SPTAuthLegacyLoginControllerImplementation", "LegacyLoginController"),
            (OauthAccessTokenBridgeHook.targetName, "OauthAccessTokenBridge"),
            ("ARTWebSocketTransport", "AblyWebSocket"),
            ("ARTSRWebSocket", "AblySRWebSocket"),
        ]
        var allFound = true
        for (className, label) in hookTargets {
            if NSClassFromString(className) != nil {
                writeDebugLog("[INIT] \(label) class found")
            } else {
                writeDebugLog("[INIT] MISSING class for \(label): \(className)")
                allFound = false
            }
        }
        if allFound {
            writeDebugLog("[INIT] All \(hookTargets.count) hook targets verified")
        }

        if EeveeSpotify.hookTarget == .v91 {

            if UserDefaults.patchType.isPatching {
                PremiumBootstrapGroup().activate()
                writeDebugLog("[INIT] Activated PremiumBootstrapGroup")

                if let hub = NSClassFromString("HUBViewModelBuilderImplementation"),
                   class_getInstanceMethod(hub, Selector(("addJSONDictionary:"))) != nil {
                    PremiumUIHooksGroup().activate()
                } else {
                    writeDebugLog("[INIT] Skipped PremiumUIHooksGroup (missing HUBViewModelBuilderImplementation/addJSONDictionary:)")
                }

                activateV91ServerSidedReminderIfAvailable()
            }

            if HomeFeedResponses.originalHooksEnabled || HomeFeedResponses.enabled {
                SpotifySessionResponsesGroup().activate()
            }

            let lyricsEnabled = UserDefaults.lyricsSource.isReplacingLyrics

            if lyricsEnabled {
                let fullscreenOK: Bool = {
                    if let cls = NSClassFromString("Lyrics_FullscreenElementPageImpl.FullscreenElementViewController") {
                        return class_getInstanceMethod(cls, #selector(UIViewController.viewDidLoad)) != nil
                    }
                    return false
                }()

                let npvOK: Bool = {
                    if let cls = NSClassFromString("NowPlaying_ScrollImpl.NPVScrollViewController") {
                        return class_getInstanceMethod(cls, #selector(UIViewController.viewWillAppear(_:))) != nil
                            && class_getInstanceMethod(cls, #selector(UIViewController.viewWillDisappear(_:))) != nil
                    }
                    return false
                }()

                if fullscreenOK {
                    BaseLyricsGroup().activate()
                } else {
                    writeDebugLog("[INIT] Skipped BaseLyricsGroup (fullscreen VC missing)")
                }

                if npvOK {
                    V91LyricsGroup().activate()
                } else {
                    writeDebugLog("[INIT] Skipped V91LyricsGroup (NPVScrollViewController missing)")
                }

                if NativeOfflineLyrics.shared.isActive,
                   let cls = NSClassFromString("SPTPlayerTrack"),
                   class_getInstanceMethod(cls, NSSelectorFromString("metadata")) != nil,
                   class_getInstanceMethod(cls, NSSelectorFromString("URI")) != nil {
                    NativeLyricsAvailabilityGroup().activate()
                    writeDebugLog("[INIT] Native lyrics availability: has_lyrics for tracks with saved provider lyrics")
                } else {
                    writeDebugLog("[INIT] Skipped NativeLyricsAvailabilityGroup (native offline lyrics inactive or SPTPlayerTrack metadata/URI missing)")
                }

                // Force has_lyrics in track metadata so the client also
                // requests lyrics for tracks Spotify has none for — without
                // the request there is nothing for the hooks above to
                // replace. Inside the lyricsEnabled gate, so the default
                // (notReplaced) source leaves track metadata untouched.
                if let cls = NSClassFromString("SPTPlayerTrack"),
                   class_getInstanceMethod(cls, NSSelectorFromString("metadata")) != nil {
                    LyricsAvailabilityGroup().activate()
                } else {
                    writeDebugLog("[INIT] Skipped LyricsAvailabilityGroup (SPTPlayerTrack or metadata missing)")
                }

            }

            if let cls = NSClassFromString("ProfileSettingsSection"),
               class_getInstanceMethod(cls, Selector(("numberOfRows"))) != nil,
               class_getInstanceMethod(cls, Selector(("didSelectRow:"))) != nil,
               class_getInstanceMethod(cls, Selector(("cellForRow:"))) != nil {

                UniversalSettingsIntegrationProfileGroup().activate()

                if NSClassFromString("SettingsViewController") != nil {
                    UniversalSettingsIntegrationSettingsVCGroup().activate()
                }
                // Removed in 9.1.36.
                if NSClassFromString("RootSettingsViewController") != nil {
                    UniversalSettingsIntegrationRootSettingsVCGroup().activate()
                }
                UniversalSettingsIntegrationNavGroup().activate()

            } else {
                writeDebugLog("[INIT] Skipped settings integration (ProfileSettingsSection API mismatch)")
            }

            // 9.1.44+: SettingsListViewController replaced ProfileSettingsSection.
            if NSClassFromString("_TtC21Settings_PlatformImpl26SettingsListViewController") != nil {
                UniversalSettingsIntegrationListVCGroup().activate()
                writeDebugLog("[INIT] Activated SettingsListViewController hook (9.1.44 path)")
            } else {
                writeDebugLog("[INIT] Settings_PlatformImpl.SettingsListViewController missing")
            }
            eeveeLog("[EeveeSpotify] Initialization complete for 9.1.x")
            TrueShuffleHook.install()
            activateEeveeProbes()
            activateSponsorBlock()
            activateKaraokeHooks()
            return
        }

        // The legacy hooks only exist before Spotify 9.2.
        if UserDefaults.experimentsOptions.showInstagramDestination,
           NSClassFromString(SPTSharingSDKHook.targetName) != nil {
            InstgramDestinationGroup().activate()
        }
        
        if UserDefaults.darkPopUps {
            DarkPopUps().activate()
        }
        
        if UserDefaults.patchType.isPatching {
            activatePremiumPatchingGroup()
        }
        
        if UserDefaults.lyricsSource.isReplacingLyrics {
            BaseLyricsGroup().activate()
            LyricsErrorHandlingGroup().activate()
            
            if EeveeSpotify.hookTarget == .v90 {
                ModernLyricsGroup().activate()
            }
            else {
                LegacyLyricsGroup().activate()
            }
        }
        
        UniversalSettingsIntegrationProfileGroup().activate()
        UniversalSettingsIntegrationSettingsVCGroup().activate()
        if NSClassFromString("RootSettingsViewController") != nil {
            UniversalSettingsIntegrationRootSettingsVCGroup().activate()
        }
        if NSClassFromString("_TtC21Settings_PlatformImpl26SettingsListViewController") != nil {
            UniversalSettingsIntegrationListVCGroup().activate()
        }
        UniversalSettingsIntegrationNavGroup().activate()
        SettingsIntegrationGroup().activate()

        activateEeveeProbes()
        activateSponsorBlock()
        activateKaraokeHooks()
    }
}
