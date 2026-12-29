import Foundation
import ObjectiveC.runtime

/// Shared pieces of the current player-state observation path, used by both Karaoke and SponsorBlock so the
/// two features can't drift apart again (Karaoke migrated to the Esperanto path.
enum PlayerServiceObservation {
    static let legacyClassName = "SPTPlayerServiceImplementation"
    static let mangledClassName = "_TtC17Player_CommonImpl30SPTPlayerServiceImplementation"

    /// Two-name fallback for the player service class: the plain name first (what older Spotify versions
    /// exported), the mangled name second (the only registered form since at least 9.1.78).
    static var targetName: String {
        if NSClassFromString(legacyClassName) != nil {
            return legacyClassName
        }
        if NSClassFromString(mangledClassName) != nil {
            return mangledClassName
        }
        return legacyClassName
    }

    /// The resolved player service class under either name, for diagnostics.
    static var resolvedClass: AnyClass? {
        NSClassFromString(legacyClassName) ?? NSClassFromString(mangledClassName)
    }

    /// Registers `observer` on the SPTEsperantoPlayer state observable.
    static func register(_ observer: AnyObject, onStateObservable observable: AnyObject) {
        let selector = Selector(("addPlayerObserver:"))
        guard observable.responds(to: selector) else {
            writeDebugLog("[Player] observable does not respond to addPlayerObserver:")
            return
        }
        _ = observable.perform(selector, with: observer)
    }

    /// Removes a registration made by `register(_:onStateObservable:)`, used when a new observable replaces
    /// the one we registered on so the old player cannot deliver the same state change twice.
    static func unregister(_ observer: AnyObject, fromStateObservable observable: AnyObject) {
        let selector = Selector(("removePlayerObserver:"))
        guard observable.responds(to: selector) else { return }
        _ = observable.perform(selector, with: observer)
    }
}
