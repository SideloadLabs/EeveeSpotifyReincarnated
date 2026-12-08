import Orion
import UIKit

/// Apple Music style opening and closing of the player:
/// - tapping the mini player morphs the capsule into the full player on a spring, and the
///   close button morphs it back into the capsule;
/// - swiping the player open or closed: the card is rounded while it follows the finger,
///   and on release a copy springs the rest of the way (into the capsule when closing).
/// Anything unexpected about Spotify's transition leaves Spotify's own animation in place.
struct PlayerMorphGroup: HookGroup {}

class PlayerMorphTransitionHook: ClassHook<NSObject> {
    typealias Group = PlayerMorphGroup
    static let targetName = "_TtC19MainUI_TabBarUIImpl24CompactOverlayTransition"

    func animateTransition(_ context: AnyObject) {
        // Taken before Spotify's animation moves anything: what the closing player looks like now.
        let prepared = PlayerMorph.prepare(target, context)
        writeDebugLog("[Motion] animateTransition \(PlayerMorph.describe(target, context))")
        orig.animateTransition(context)
        PlayerMorph.run(target, context, prepared)
    }

    // The transition is also an interaction controller: UIKit starts it here instead of
    // animateTransition (swipes and closing go this way).
    func startInteractiveTransition(_ context: AnyObject) {
        let prepared = PlayerMorph.prepare(target, context)
        writeDebugLog("[Motion] startInteractiveTransition \(PlayerMorph.describe(target, context))")
        orig.startInteractiveTransition(context)
        PlayerMorph.run(target, context, prepared)
    }
}

func activatePlayerMorph() {
    guard UserDefaults.playerExtrasOptions.liveMotion else { return }
    guard NSClassFromString(PlayerMorphTransitionHook.targetName) != nil else {
        writeDebugLog("[Motion] player morph skipped: transition class missing")
        return
    }
    PlayerMorphGroup().activate()
}

extension MotionSpring {
    static func screenCornerRadius(_ view: UIView) -> CGFloat {
        let screen = view.window?.screen ?? UIScreen.main
        let key = "_displayCornerRadius"
        if screen.responds(to: NSSelectorFromString(key)), let radius = screen.value(forKey: key) as? CGFloat, radius > 0 {
            return radius
        }
        return 44
    }
}

// MARK: - Tap: morph between the capsule and the player

enum PlayerMorph {
    struct Prepared {
        let collapsing: Bool
        let expanding: Bool
        let snapshot: UIView?
        let playerFrameInWindow: CGRect
    }

    static func describe(_ transition: NSObject, _ raw: AnyObject) -> String {
        guard let context = raw as? UIViewControllerContextTransitioning else { return "no context" }
        let to = context.viewController(forKey: .to).map { NSStringFromClass(type(of: $0)) } ?? "-"
        let from = context.viewController(forKey: .from).map { NSStringFromClass(type(of: $0)) } ?? "-"
        let animator = ivar(transition, "animator")
        return "interactive=\(context.isInteractive) dir=\(byteIvar(transition, "direction").map(String.init) ?? "?") "
            + "toPresented=\(context.viewController(forKey: .to)?.isBeingPresented == true) "
            + "fromDismissed=\(context.viewController(forKey: .from)?.isBeingDismissed == true) "
            + "to=\(to) from=\(from) toView=\(context.view(forKey: .to) != nil) fromView=\(context.view(forKey: .from) != nil) "
            + "animator=\(animator.map { String(describing: type(of: $0)) } ?? "nil")"
    }

    static func ivar(_ object: AnyObject, _ name: String) -> AnyObject? {
        guard let ivar = class_getInstanceVariable(type(of: object), name) else { return nil }
        return object_getIvar(object, ivar) as AnyObject?
    }

    /// A Swift enum field without payloads is one byte: its case index.
    private static func byteIvar(_ object: AnyObject, _ name: String) -> UInt8? {
        guard let ivar = class_getInstanceVariable(type(of: object), name) else { return nil }
        let base = Unmanaged.passUnretained(object).toOpaque()
        return base.load(fromByteOffset: ivar_getOffset(ivar), as: UInt8.self)
    }

    static func direction(_ transition: NSObject, _ context: UIViewControllerContextTransitioning) -> (expanding: Bool, collapsing: Bool) {
        let toVC = context.viewController(forKey: .to)
        let fromVC = context.viewController(forKey: .from)
        if toVC?.isBeingPresented == true { return (true, false) }
        if fromVC?.isBeingDismissed == true { return (false, true) }
        // Spotify's own `direction` enum: expand, collapse (declaration order).
        switch byteIvar(transition, "direction") {
        case 0?: return (true, false)
        case 1?: return (false, true)
        default: return (false, false)
        }
    }

    static func prepare(_ transition: NSObject, _ raw: AnyObject) -> Prepared? {
        guard UserDefaults.playerExtrasOptions.liveMotion,
              let context = raw as? UIViewControllerContextTransitioning, !context.isInteractive else { return nil }
        let (expanding, collapsing) = direction(transition, context)
        var snapshot: UIView?
        var frame = CGRect.zero
        if collapsing, let player = context.view(forKey: .from) ?? context.viewController(forKey: .from)?.view,
           let window = player.window {
            snapshot = player.snapshotView(afterScreenUpdates: false)
            frame = player.convert(player.bounds, to: window)
        }
        return Prepared(collapsing: collapsing, expanding: expanding, snapshot: snapshot, playerFrameInWindow: frame)
    }

    static func run(_ transition: NSObject, _ raw: AnyObject, _ prepared: Prepared?) {
        guard let context = raw as? UIViewControllerContextTransitioning else { return }
        if context.isInteractive {
            let (expanding, collapsing) = direction(transition, context)
            if (collapsing || expanding), UserDefaults.playerExtrasOptions.liveMotion {
                InteractiveCollapse.begin(transition, context, expanding: expanding)
            }
            return
        }
        guard let prepared, prepared.expanding || prepared.collapsing else { return }
        let animator = ivar(transition, "animator") as? UIViewPropertyAnimator
        let bar = ivar(transition, "npbView") as? UIView
        let tabBar = ivar(transition, "tabBarView") as? UIView
        writeDebugLog("[Motion] run expanding=\(prepared.expanding) collapsing=\(prepared.collapsing) snapshot=\(prepared.snapshot != nil) "
            + "animator=\(animator.map { "state \($0.state.rawValue) running \($0.isRunning)" } ?? "nil") bar=\(bar != nil) barInWindow=\(bar?.window != nil) tabBar=\(tabBar != nil)")
        guard let animator, animator.state == .active, let bar, let window = bar.window ?? context.containerView.window else { return }
        let barFrame = bar.convert(bar.bounds, to: window)
        guard barFrame.width > 40, barFrame.height > 20 else { return }

        if prepared.expanding {
            guard let player = context.view(forKey: .to) ?? context.viewController(forKey: .to)?.view,
                  player.isDescendant(of: context.containerView) else { return }
            let barSnapshot = bar.snapshotView(afterScreenUpdates: false)
            let tabSnapshot = tabBar.flatMap { $0.window != nil ? $0.snapshotView(afterScreenUpdates: false) : nil }
            let tabFrame = tabBar.map { $0.convert($0.bounds, to: window) } ?? .zero
            // Spotify's own animation lands in its final state at once; the morph takes over.
            animator.stopAnimation(false)
            animator.finishAnimation(at: .end)
            expand(player, from: barFrame, barSnapshot: barSnapshot, tabSnapshot: tabSnapshot, tabFrame: tabFrame,
                   container: context.containerView, window: window)
        } else {
            guard let snapshot = prepared.snapshot else { return }
            animator.stopAnimation(false)
            animator.finishAnimation(at: .end)
            let landedBar = bar.window != nil ? bar.convert(bar.bounds, to: window) : barFrame
            collapse(snapshot, from: prepared.playerFrameInWindow, to: landedBar, tabBar: tabBar, window: window)
        }
    }

    // MARK: Geometry

    /// The player's transform at the start of an expand (end of a collapse): shrunk a little
    /// and moved so its center sits on the mini player's.
    private static func startTransform(full: CGRect, bar: CGRect) -> (CGAffineTransform, CGRect) {
        let scale = min(1, max(0.86, bar.width / max(full.width, 1)))
        let ty = bar.midY - full.midY
        let transform = CGAffineTransform(translationX: 0, y: ty).scaledBy(x: scale, y: scale)
        // The bar's rectangle in the player's own (transformed) coordinates, for the mask.
        let size = CGSize(width: bar.width / scale, height: bar.height / scale)
        let center = CGPoint(x: full.width / 2 + (bar.midX - full.midX) / scale, y: full.height / 2)
        let local = CGRect(x: center.x - size.width / 2, y: center.y - size.height / 2, width: size.width, height: size.height)
        return (transform, local)
    }

    private static func spring(_ duration: TimeInterval, bounce: CGFloat, _ animations: @escaping () -> Void,
                               completion: ((Bool) -> Void)? = nil) {
        if #available(iOS 17.0, *) {
            UIView.animate(springDuration: duration, bounce: bounce, initialSpringVelocity: 0, delay: 0,
                           options: [.allowUserInteraction, .beginFromCurrentState], animations: animations, completion: completion)
        } else {
            UIView.animate(withDuration: duration, delay: 0, usingSpringWithDamping: 1 - bounce, initialSpringVelocity: 0,
                           options: [.allowUserInteraction, .beginFromCurrentState], animations: animations, completion: completion)
        }
    }

    // MARK: Expand

    private static func expand(_ player: UIView, from barFrame: CGRect, barSnapshot: UIView?, tabSnapshot: UIView?,
                               tabFrame: CGRect, container: UIView, window: UIWindow) {
        let full = player.convert(player.bounds, to: window)
        guard full.width > 0, full.height > 0 else { return }
        let barInContainer = window.convert(barFrame, to: container)
        let fullInContainer = window.convert(full, to: container)
        let (start, maskStart) = startTransform(full: fullInContainer, bar: barInContainer)
        let barRadius = min(barFrame.height / 2, 30)
        let screenRadius = MotionSpring.screenCornerRadius(window)

        let mask = UIView(frame: maskStart)
        mask.backgroundColor = .black
        mask.layer.cornerCurve = .continuous
        mask.layer.cornerRadius = barRadius / max(start.a, 0.01)
        player.mask = mask
        player.transform = start

        if let tabSnapshot {
            tabSnapshot.frame = window.convert(tabFrame, to: container)
            container.insertSubview(tabSnapshot, belowSubview: player)
        }
        if let barSnapshot {
            barSnapshot.frame = barInContainer
            barSnapshot.isUserInteractionEnabled = false
            container.addSubview(barSnapshot)
        }

        spring(0.56, bounce: 0.16, {
            player.transform = .identity
            mask.frame = player.bounds
            mask.layer.cornerRadius = screenRadius
            if let barSnapshot {
                // The mini player rides up with the growing card while fading out.
                barSnapshot.frame = CGRect(x: fullInContainer.minX, y: fullInContainer.minY + window.safeAreaInsets.top,
                                           width: fullInContainer.width, height: barInContainer.height)
            }
            if let tabSnapshot {
                tabSnapshot.transform = CGAffineTransform(translationX: 0, y: tabSnapshot.bounds.height)
                tabSnapshot.alpha = 0
            }
        }, completion: { _ in
            player.mask = nil
            player.transform = .identity
            barSnapshot?.removeFromSuperview()
            tabSnapshot?.removeFromSuperview()
        })
        UIView.animate(withDuration: 0.2, delay: 0, options: [.curveEaseOut, .allowUserInteraction]) {
            barSnapshot?.alpha = 0
        }
    }

    // MARK: Collapse

    static func collapse(_ snapshot: UIView, from playerFrame: CGRect, to barFrame: CGRect, tabBar: UIView?, window: UIWindow) {
        guard playerFrame.width > 0 else { return }
        snapshot.frame = playerFrame
        snapshot.isUserInteractionEnabled = false
        snapshot.clipsToBounds = false
        window.addSubview(snapshot)
        let (end, maskEnd) = startTransform(full: playerFrame, bar: barFrame)
        let screenRadius = MotionSpring.screenCornerRadius(window)

        let mask = UIView(frame: snapshot.bounds)
        mask.backgroundColor = .black
        mask.layer.cornerCurve = .continuous
        mask.layer.cornerRadius = screenRadius
        snapshot.mask = mask

        // The tab bar rises back while the card shrinks into the mini player.
        if let tabBar, tabBar.window != nil {
            let height = tabBar.bounds.height
            tabBar.transform = CGAffineTransform(translationX: 0, y: height)
            spring(0.36, bounce: 0.1, { tabBar.transform = .identity }, completion: { _ in tabBar.transform = .identity })
        }

        spring(0.36, bounce: 0.1, {
            snapshot.transform = end
            mask.frame = maskEnd
            mask.layer.cornerRadius = min(barFrame.height / 2, 30) / max(end.a, 0.01)
        }, completion: { _ in
            snapshot.removeFromSuperview()
        })
        // Fades into the real mini player underneath as it lands.
        UIView.animate(withDuration: 0.14, delay: 0.14, options: [.curveEaseIn, .allowUserInteraction]) {
            snapshot.alpha = 0
        }
    }

}

/// Spotify closes the player as an interactive transition: the card follows the finger,
/// then Spotify's animator slides it the rest of the way. While dragging the card gets
/// rounded corners; once Spotify decides to finish, a snapshot of the card morphs into
/// the mini player instead, and the tab bar rises after the transition completes.
enum InteractiveCollapse {
    private struct Active {
        weak var context: AnyObject?
        weak var transition: NSObject?
        weak var player: UIView?
        weak var bar: UIView?
        weak var tabBar: UIView?
        var expanding = false
        var morphed = false
        weak var copy: UIView?
        var copyLanded = false
        var completed = false
    }

    private static var active: Active?
    private static var pendingReveal: Active?
    private static var swizzled = Set<ObjectIdentifier>()

    /// Swipe-open released: a copy of the card springs the rest of the way up, then the
    /// real player (kept hidden meanwhile) takes its place.
    private static func finishExpand(_ state: inout Active, player: UIView, window: UIWindow) {
        let layer = player.layer.presentation() ?? player.layer
        let current = player.superview?.convert(layer.frame, to: window) ?? layer.frame
        var final = window.bounds
        if let context = state.context as? UIViewControllerContextTransitioning,
           let controller = context.viewController(forKey: .to) {
            let frame = context.finalFrame(for: controller)
            if frame.width > 0 { final = context.containerView.convert(frame, to: window) }
        }
        guard current.width > 0, abs(current.minY - final.minY) > 2,
              let copy = player.snapshotView(afterScreenUpdates: false) else { return }
        let radius = MotionSpring.screenCornerRadius(window)
        copy.frame = current
        copy.isUserInteractionEnabled = false
        copy.layer.cornerCurve = .continuous
        copy.layer.cornerRadius = radius
        copy.layer.masksToBounds = true
        window.addSubview(copy)
        player.alpha = 0
        if let transition = state.transition {
            for name in ["npbSnapshotView", "tabBarSnapshotView"] {
                (PlayerMorph.ivar(transition, name) as? UIView)?.alpha = 0
            }
        }
        state.morphed = true
        state.copy = copy
        writeDebugLog("[Motion] expand morph from \(Int(current.minY)) to \(Int(final.minY))")
        let animations = { copy.frame = final }
        let landed: (Bool) -> Void = { _ in
            if var waiting = pendingReveal, waiting.copy === copy {
                pendingReveal = nil
                waiting.copyLanded = true
                revealExpanded(waiting, finished: true)
            } else if var running = active, running.copy === copy {
                running.copyLanded = true
                active = running
            } else {
                copy.removeFromSuperview()
            }
        }
        if #available(iOS 17.0, *) {
            UIView.animate(springDuration: 0.4, bounce: 0.06, initialSpringVelocity: 0, delay: 0,
                           options: [.allowUserInteraction], animations: animations, completion: landed)
        } else {
            UIView.animate(withDuration: 0.4, delay: 0, usingSpringWithDamping: 0.92, initialSpringVelocity: 0,
                           options: [.allowUserInteraction], animations: animations, completion: landed)
        }
    }

    private static func revealExpanded(_ state: Active, finished: Bool) {
        if let player = state.player {
            player.alpha = 1
            player.layer.cornerRadius = 0
            player.layer.masksToBounds = false
        }
        guard let copy = state.copy else { return }
        // A short cross-fade hides any one-pixel difference between the copy and the live view.
        UIView.animate(withDuration: finished ? 0.12 : 0, animations: { copy.alpha = 0 }) { _ in copy.removeFromSuperview() }
    }

    static func begin(_ transition: NSObject, _ context: UIViewControllerContextTransitioning, expanding: Bool) {
        let key: UITransitionContextViewKey = expanding ? .to : .from
        let controllerKey: UITransitionContextViewControllerKey = expanding ? .to : .from
        guard let player = context.view(forKey: key) ?? context.viewController(forKey: controllerKey)?.view,
              let window = player.window ?? context.containerView.window else { return }
        install(on: context)
        active = Active(context: context, transition: transition, player: player,
                        bar: PlayerMorph.ivar(transition, "npbView") as? UIView,
                        tabBar: PlayerMorph.ivar(transition, "tabBarView") as? UIView,
                        expanding: expanding)
        player.layer.cornerCurve = .continuous
        player.layer.cornerRadius = MotionSpring.screenCornerRadius(window)
        player.layer.masksToBounds = true
        writeDebugLog(expanding ? "[Motion] swipe expand began" : "[Motion] swipe collapse began")
    }

    /// The transition context is a UIKit private class; its two calls are wrapped once.
    private static func install(on context: AnyObject) {
        guard let cls = object_getClass(context), !swizzled.contains(ObjectIdentifier(cls)) else { return }
        swizzled.insert(ObjectIdentifier(cls))

        let finish = NSSelectorFromString("finishInteractiveTransition")
        if let method = class_getInstanceMethod(cls, finish) {
            typealias Fn = @convention(c) (AnyObject, Selector) -> Void
            let original = unsafeBitCast(method_getImplementation(method), to: Fn.self)
            let block: @convention(block) (AnyObject) -> Void = { object in
                willFinish(object)
                original(object, finish)
            }
            method_setImplementation(method, imp_implementationWithBlock(block))
        }

        let complete = NSSelectorFromString("completeTransition:")
        if let method = class_getInstanceMethod(cls, complete) {
            typealias Fn = @convention(c) (AnyObject, Selector, Bool) -> Void
            let original = unsafeBitCast(method_getImplementation(method), to: Fn.self)
            let block: @convention(block) (AnyObject, Bool) -> Void = { object, finished in
                original(object, complete, finished)
                didComplete(object, finished)
            }
            method_setImplementation(method, imp_implementationWithBlock(block))
        }
    }

    private static func willFinish(_ context: AnyObject) {
        guard var state = active, state.context === context, !state.morphed,
              let player = state.player, let window = player.window else { return }
        if state.expanding {
            finishExpand(&state, player: player, window: window)
            active = state
            return
        }
        // Where the card is on screen now (the animator's model values are already the end state).
        let layer = player.layer.presentation() ?? player.layer
        let frameInParent = layer.frame
        let current = player.superview?.convert(frameInParent, to: window) ?? frameInParent
        guard let snapshot = player.snapshotView(afterScreenUpdates: false), current.width > 0 else { return }
        let barFrame = state.bar.flatMap { bar -> CGRect? in
            let frame = bar.convert(bar.bounds, to: window)
            return frame.width > 40 && frame.height > 20 ? frame : nil
        } ?? CGRect(x: 12, y: window.bounds.height - window.safeAreaInsets.bottom - 120,
                    width: window.bounds.width - 24, height: 64)
        state.morphed = true
        active = state
        player.alpha = 0
        // Spotify's own sliding copies of the bars (where the glass glitches) stay hidden.
        if let transition = state.transition {
            for name in ["npbSnapshotView", "tabBarSnapshotView"] {
                (PlayerMorph.ivar(transition, name) as? UIView)?.alpha = 0
            }
        }
        snapshot.layer.cornerCurve = .continuous
        writeDebugLog("[Motion] collapse morph from \(Int(current.minY)) to bar \(Int(barFrame.minY))")
        PlayerMorph.collapse(snapshot, from: current, to: barFrame, tabBar: nil, window: window)
    }

    private static func didComplete(_ context: AnyObject, _ finished: Bool) {
        guard var state = active, state.context === context else { return }
        if state.expanding {
            state.completed = true
            active = nil
            // The real player shows once the copy has landed on it.
            if !finished || state.copy == nil || state.copyLanded {
                revealExpanded(state, finished: finished)
            } else {
                pendingReveal = state
            }
            return
        }
        active = nil
        if let player = state.player {
            player.layer.cornerRadius = 0
            player.layer.masksToBounds = false
            if !finished { player.alpha = 1 }
        }
        guard finished, state.morphed, let tabBar = state.tabBar, tabBar.window != nil else { return }
        // The tab bar rises back as the card lands in the mini player.
        tabBar.transform = CGAffineTransform(translationX: 0, y: tabBar.bounds.height * 0.6)
        tabBar.alpha = 0
        let animations = {
            tabBar.transform = .identity
            tabBar.alpha = 1
        }
        if #available(iOS 17.0, *) {
            UIView.animate(springDuration: 0.32, bounce: 0.12, initialSpringVelocity: 0, delay: 0,
                           options: [.allowUserInteraction], animations: animations) { _ in tabBar.transform = .identity }
        } else {
            UIView.animate(withDuration: 0.32, delay: 0, usingSpringWithDamping: 0.85, initialSpringVelocity: 0,
                           options: [.allowUserInteraction], animations: animations) { _ in tabBar.transform = .identity }
        }
    }
}
