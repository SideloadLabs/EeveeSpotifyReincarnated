import Foundation
import Orion
import UIKit
import ObjectiveC.runtime

private var karaokeObserverRegistered = false
// Weak: it only answers "is this a new player object?" (see SponsorBlockHooks).
private weak var karaokeRegisteredObservable: AnyObject?
private let karaokeObserver = EeveeKaraokeObserver()

// didChangeState: is the confirmed real SPTPlayerObserver protocol method — found via binary string
// inspection (the type-encoding string `v24@0:8@"<SPTPlayerObserver>"16` next to it confirms the argument.
@objc final class EeveeKaraokeObserver: NSObject {
    @objc func didChangeState(_ newState: AnyObject) {
        KaraokePlaybackTracker.shared.processStateChange(state: newState)
        DispatchQueue.main.async {
            KaraokeGestureTrigger.shared.attachIfNeeded()
        }
    }

    @objc func player(_ player: AnyObject, stateDidChange newState: AnyObject) {
        KaraokePlaybackTracker.shared.notePlayer(player)
        KaraokePlaybackTracker.shared.processStateChange(state: newState)
        DispatchQueue.main.async {
            KaraokeGestureTrigger.shared.attachIfNeeded()
        }
    }

    @objc func player(_ player: AnyObject, stateDidChange newState: AnyObject, fromState oldState: AnyObject) {
        KaraokePlaybackTracker.shared.notePlayer(player)
        KaraokePlaybackTracker.shared.processStateChange(state: newState)
        DispatchQueue.main.async {
            KaraokeGestureTrigger.shared.attachIfNeeded()
        }
    }

    @objc func player(_ player: AnyObject, didEncounterError error: AnyObject) {}
    @objc func player(_ player: AnyObject, didMoveToRelativeTrack relativeIndex: Int) {}
    @objc func player(_ player: AnyObject, queueDidChange queue: AnyObject) {}
}

// Separate hook (not reusing SponsorBlock's PlayerServiceObserverHook) so the karaoke overlay's playback
// tracking works independently of whether SponsorBlock is enabled/active. addPlayerObserver supports
class KaraokePlayerServiceObserverHook: ClassHook<NSObject> {
    typealias Group = KaraokeGroup

    // "SPTPlayerServiceImplementation" alone stopped resolving as of the 9.1.78 IPA I was given to inspect —
    // `NSClassFromString` on that bare name returned nil, which meant this hook silently never attached.
    static var targetName: String {
        if NSClassFromString("SPTPlayerServiceImplementation") != nil {
            return "SPTPlayerServiceImplementation"
        }
        if NSClassFromString("_TtC17Player_CommonImpl30SPTPlayerServiceImplementation") != nil {
            return "_TtC17Player_CommonImpl30SPTPlayerServiceImplementation"
        }
        return "SPTPlayerServiceImplementation"
    }

    func addPlayerObserver(_ observer: AnyObject) {
        orig.addPlayerObserver(observer)
        if !karaokeObserverRegistered {
            karaokeObserverRegistered = true
            writeDebugLog("[Karaoke] registering playback observer on service")
            orig.addPlayerObserver(karaokeObserver)
        }
    }
}

struct KaraokeGroup: HookGroup {}

private var didDumpStateObservable = false

// provideStateObservable() is the real, currently-used method on this class (confirmed via the [KaraokeProbe]
// PlayerService(...) dump from activateKaraokeHooks below) — addPlayerObserver:/removePlayerObserver.
class KaraokeStateObservableProbeHook: ClassHook<NSObject> {
    typealias Group = KaraokeGroup
    static var targetName: String { KaraokePlayerServiceObserverHook.targetName }

    func provideStateObservable() -> AnyObject {
        let observable = orig.provideStateObservable()
        if !didDumpStateObservable {
            didDumpStateObservable = true
            karaokeDumpClassMethods("stateObservable", of: observable)
        }
        // Register again when the player object changes: it is rebuilt on logout/login, and
        // registering once left the playing track and position frozen until a restart.
        if !karaokeObserverRegistered, karaokeRegisteredObservable !== observable {
            if let previous = karaokeRegisteredObservable {
                PlayerServiceObservation.unregister(karaokeObserver, fromStateObservable: previous)
            }
            karaokeRegisteredObservable = observable
            KaraokePlaybackTracker.shared.notePlayer(observable)
            writeDebugLog("[Karaoke] registering playback observer on SPTEsperantoPlayer via provideStateObservable")
            PlayerServiceObservation.register(karaokeObserver, onStateObservable: observable)
        }
        return observable
    }
}

func activateKaraokeHooks() {
    _ = LyricsLaunchSource.value
    // Mirrors the same two-name fallback as KaraokePlayerServiceObserverHook above — this is only the startup
    // diagnostic log.
    let legacyName = "SPTPlayerServiceImplementation"
    let mangledName = "_TtC17Player_CommonImpl30SPTPlayerServiceImplementation"
    let resolvedClass: AnyClass? = NSClassFromString(legacyName) ?? NSClassFromString(mangledName)
    let resolvedName = resolvedClass.map { NSStringFromClass($0) }
    writeDebugLog("[Karaoke] activate: class=\(resolvedName ?? "<missing>")")
    KaraokeGroup().activate()
    writeDebugLog("[Karaoke] hook group activated")

    // -addPlayerObserver: exists on this class (Orion found it enough to report a hook failure rather than a
    // missing-target error.
    if let resolvedClass = resolvedClass {
        karaokeDumpClassMethods("PlayerService(\(resolvedName ?? "?"))", ofClass: resolvedClass)
    }

    activateKaraokeInlineCard()
    DispatchQueue.main.async {
        TouchFreezeProbe.shared.start()
        MainThreadWatchdog.shared.start()
    }
    activateKaraokeFooterButton()
}
