import EeveeSpotifyC
import Orion
import UIKit

struct PlayerGesturesGroup: HookGroup {}
struct PlayerPlaybackCaptureGroup: HookGroup {}
struct PlayerStatefulCaptureGroup: HookGroup {}
struct PlayerTiltSuppressGroup: HookGroup {}

private var playbackCaptureActivated = false

func activatePlaybackControllerCaptureIfNeeded() {
    guard !playbackCaptureActivated else { return }
    guard let playback = NSClassFromString(PlayerPlaybackControllerHook.targetName) else { return }
    guard class_getInstanceMethod(playback, NSSelectorFromString("initWithPlayer:testManager:inStreamClient:")) != nil else {
        return
    }
    playbackCaptureActivated = true
    PlayerPlaybackCaptureGroup().activate()
}

@objc private protocol NowPlayingPlayback {
    func seekForwardBySeconds(_ seconds: Double)
    func seekBackwardBySeconds(_ seconds: Double)
    func skipToNextWhileDragging(_ dragging: Bool)
    func skipToPreviousWhileDragging(_ dragging: Bool)
    func setPaused(_ paused: Bool)
    var isPaused: Bool { get }
    var seekingAllowed: Bool { get }
}

@objc private protocol StatefulPlayerSeeking {
    func seekRelativeToCurrentPositionBy(_ seconds: Double)
    var disallowSeeking: Bool { get }
    var position: Double { get }
    var duration: Double { get }
}

enum PlayerZoneAction: String {
    case seekBack, seekForward, playPause, previous, next

    var symbol: String {
        switch self {
        case .seekBack: return "gobackward.10"
        case .seekForward: return "goforward.10"
        case .playPause: return "playpause.fill"
        case .previous: return "backward.fill"
        case .next: return "forward.fill"
        }
    }

    var buttonId: String? {
        switch self {
        case .seekBack, .seekForward: return nil
        case .previous: return "SPTNowPlayingPreviousTrackButton"
        case .next: return "SPTNowPlayingNextTrackButton"
        case .playPause: return "SPTNowPlayingPlayButton"
        }
    }
}

final class PlayerGestures: NSObject, UIGestureRecognizerDelegate {
    static let shared = PlayerGestures()
    static let options = UserDefaults.playerExtrasOptions
    static let attachMeter = PerfMeter("Gestures][Attach")
    static weak var playback: NSObject?
    static weak var statefulPlayer: NSObject?
    private static var tapKey: UInt8 = 0
    private static let seekStep = 10.0

    private let actions: [PlayerZoneAction] = {
        let sides: [PlayerZoneAction] = PlayerGestures.options.doubleTap == .seek ? [.seekBack, .seekForward] : [.previous, .next]
        return PlayerGestures.options.threeZones ? [sides[0], .playPause, sides[1]] : sides
    }()

    func attach(to host: UIView) {
        guard objc_getAssociatedObject(host, &Self.tapKey) == nil else { return }
        let tap = UITapGestureRecognizer(target: self, action: #selector(doubleTapped(_:)))
        tap.numberOfTapsRequired = 2
        tap.delegate = self
        host.addGestureRecognizer(tap)
        objc_setAssociatedObject(host, &Self.tapKey, tap, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
        (other as? UITapGestureRecognizer)?.numberOfTapsRequired == 1
    }

    // The host is the sideways-scrolled cover list, so its bounds origin is the scroll offset.
    @objc private func doubleTapped(_ tap: UITapGestureRecognizer) {
        guard let host = tap.view, host.bounds.width > 0 else { return }
        let x = tap.location(in: host).x - host.bounds.minX
        let index = max(0, min(actions.count - 1, Int(x / host.bounds.width * CGFloat(actions.count))))
        let action = actions[index]
        if let failure = perform(action, near: host) {
            eeveeLog("[EeveeSpotify][Gestures] Double tap %@ FAILED: %@", action.rawValue, failure)
        }
        PlayerHaptics.impact()
        showBubble(action, zone: index, in: host)
    }

    private func perform(_ action: PlayerZoneAction, near host: UIView) -> String? {
        if let object = Self.playback {
            let player = unsafeBitCast(object, to: NowPlayingPlayback.self)
            switch action {
            case .seekBack: if player.seekingAllowed { player.seekBackwardBySeconds(Self.seekStep) }
            case .seekForward: if player.seekingAllowed { player.seekForwardBySeconds(Self.seekStep) }
            case .playPause: player.setPaused(!player.isPaused)
            case .previous: player.skipToPreviousWhileDragging(false)
            case .next: player.skipToNextWhileDragging(false)
            }
            return nil
        }
        var action = action
        if action.buttonId == nil, let object = Self.statefulPlayer {
            let player = unsafeBitCast(object, to: StatefulPlayerSeeking.self)
            guard !player.disallowSeeking else { return nil }
            let forward = action == .seekForward
            guard forward, player.duration > 0, player.position + Self.seekStep >= player.duration else {
                player.seekRelativeToCurrentPositionBy(forward ? Self.seekStep : -Self.seekStep)
                return nil
            }
            // Past the end is the next track, as in Spotify's old controller.
            action = .next
        }
        guard let id = action.buttonId else { return "no controller" }
        let button = host.window?.eeveeFirst(UIView.self) { $0.accessibilityIdentifier == id }
        return button.map { EeveeFireTap($0) } == true ? nil : "no controller or button"
    }

    private func showBubble(_ action: PlayerZoneAction, zone: Int, in host: UIView) {
        guard let parent = host.superview else { return }
        let size: CGFloat = 64
        let width = host.frame.width / CGFloat(actions.count)
        let center = CGPoint(x: host.frame.minX + width * (CGFloat(zone) + 0.5), y: host.frame.midY)
        let effect: UIVisualEffect
        if #available(iOS 26.0, *) { effect = UIGlassEffect(style: .regular) } else { effect = UIBlurEffect(style: .systemThinMaterialDark) }
        let bubble = UIVisualEffectView(effect: effect)
        bubble.frame = CGRect(x: center.x - size / 2, y: center.y - size / 2, width: size, height: size)
        bubble.layer.cornerRadius = size / 2
        bubble.clipsToBounds = true
        bubble.isUserInteractionEnabled = false
        bubble.overrideUserInterfaceStyle = .dark
        let icon = UIImageView(image: UIImage(systemName: action.symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 24, weight: .semibold)))
        icon.tintColor = .white
        icon.contentMode = .center
        icon.frame = bubble.bounds
        bubble.contentView.addSubview(icon)
        parent.addSubview(bubble)
        bubble.alpha = 0
        bubble.transform = CGAffineTransform(scaleX: 0.7, y: 0.7)
        UIView.animate(withDuration: 0.18, delay: 0, options: .curveEaseOut) {
            bubble.alpha = 1
            bubble.transform = .identity
        } completion: { _ in
            UIView.animate(withDuration: 0.3, delay: 0.35, options: .curveEaseIn) {
                bubble.alpha = 0
            } completion: { _ in bubble.removeFromSuperview() }
        }
    }
}

class PlayerPlaybackControllerHook: ClassHook<NSObject> {
    typealias Group = PlayerPlaybackCaptureGroup
    static let targetName = "SPTNowPlayingPlaybackControllerImplementation"

    func initWithPlayer(_ player: AnyObject?, testManager: AnyObject?, inStreamClient: AnyObject?) -> Target {
        let controller = orig.initWithPlayer(player, testManager: testManager, inStreamClient: inStreamClient)
        PlayerGestures.playback = controller
        return controller
    }
}

// Spotify 9.2.10 rewrote the controller above in Swift, without ObjC methods. The player it drives still has them.
class PlayerStatefulPlayerHook: ClassHook<NSObject> {
    typealias Group = PlayerStatefulCaptureGroup
    static let targetName = "_TtC23NowPlaying_PlatformImpl28StatefulPlayerImplementation"

    func player(_ player: AnyObject?, stateDidChange state: AnyObject?) {
        orig.player(player, stateDidChange: state)
        // Keep the first: a later one can belong to a page that closes.
        if PlayerGestures.statefulPlayer == nil { PlayerGestures.statefulPlayer = target }
    }
}

class PlayerCoverGestureHook: ClassHook<UIView> {
    typealias Group = PlayerGesturesGroup
    static let targetName = "_TtC35NowPlaying_ContentLayerPlatformImpl24AccessibleCollectionView"

    func layoutSubviews() {
        orig.layoutSubviews()
        PlayerGestures.attachMeter.measure { PlayerGestures.shared.attach(to: target) }
    }
}

// The cover's single tap opens tilt mode, which is the first half of every double tap.
class PlayerTiltSuppressHook: ClassHook<UIView> {
    typealias Group = PlayerTiltSuppressGroup
    static let targetName = "_TtC35CreativeWorkCommons_CoverArtTiltKit16CoverArtTiltView"

    func handleTap() {
        guard !PlayerPlacement.contains(target) else { return }
        orig.handleTap()
    }
}

func activatePlayerGestures() {
    let options = PlayerGestures.options
    guard options.doubleTap != .off else { return }
    let start = CFAbsoluteTimeGetCurrent()
    guard NSClassFromString(PlayerCoverGestureHook.targetName) != nil else {
        eeveeLog("[EeveeSpotify][Gestures] Skipped: missing %@", PlayerCoverGestureHook.targetName)
        return
    }
    func absent(_ name: String, _ selectors: [String]) -> [String] {
        guard let cls = NSClassFromString(name) else { return [name] }
        return selectors.filter { class_getInstanceMethod(cls, NSSelectorFromString($0)) == nil }
    }
    let noController = absent(PlayerPlaybackControllerHook.targetName, [
        "initWithPlayer:testManager:inStreamClient:", "seekForwardBySeconds:", "seekBackwardBySeconds:",
        "skipToNextWhileDragging:", "skipToPreviousWhileDragging:", "setPaused:", "isPaused", "seekingAllowed"])
    if noController.isEmpty {
        activatePlaybackControllerCaptureIfNeeded()
    } else {
        let noPlayer = absent(PlayerStatefulPlayerHook.targetName, [
            "player:stateDidChange:", "seekRelativeToCurrentPositionBy:", "disallowSeeking", "position", "duration"])
        guard noPlayer.isEmpty else {
            eeveeLog("[EeveeSpotify][Gestures] Skipped: missing %@", (noController + noPlayer).joined(separator: ", "))
            return
        }
        PlayerStatefulCaptureGroup().activate()
    }
    PlayerGesturesGroup().activate()
    let tilt = NSClassFromString(PlayerTiltSuppressHook.targetName)
    let suppressTilt = class_getInstanceMethod(tilt, NSSelectorFromString("handleTap")) != nil
    if suppressTilt { PlayerTiltSuppressGroup().activate() }
    eeveeLog("[EeveeSpotify][Gestures] Active: %@, %d zones, %@, tilt %@ (%.2f ms)", options.doubleTap.rawValue,
             options.threeZones ? 3 : 2, noController.isEmpty ? "controller" : "stateful player", suppressTilt ? "suppressed" : "untouched", (CFAbsoluteTimeGetCurrent() - start) * 1000)
}
