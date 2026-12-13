import Orion
import UIKit

/// The mini player reacts to touch like Liquid Glass: it swells under the finger, stretches
/// after it while dragged and bounces back on release. The scaling is applied to the
/// container around the bar, so the glass capsule and its content move together, and it
/// is done through sublayerTransform, so Spotify's own frames and transforms stay untouched.
struct MiniPlayerPressGroup: HookGroup {}

class MiniPlayerPressHook: ClassHook<UIViewController> {
    typealias Group = MiniPlayerPressGroup
    static let targetName = "_TtC18NowPlaying_BarImpl27NowPlayingBarViewController"

    func viewDidLayoutSubviews() {
        orig.viewDidLayoutSubviews()
        guard let view = target.viewIfLoaded else { return }
        // The Liquid Glass capsule lives in the container around the bar: scale that, so
        // the glass and the content swell together.
        let container = target.parent.flatMap {
            NSStringFromClass(type(of: $0)).contains("NowPlayingBarContainer") ? $0.viewIfLoaded : nil
        }
        MiniPlayerPress.shared.install(on: view, scaling: container ?? view)
    }
}

func activateMiniPlayerPress() {
    guard UserDefaults.playerExtrasOptions.liveMotion else { return }
    guard NSClassFromString(MiniPlayerPressHook.targetName) != nil else {
        writeDebugLog("[Motion] mini player press skipped: bar class missing")
        return
    }
    MiniPlayerPressGroup().activate()
}

// MARK: - Springs

enum MotionSpring {
    /// Animates a layer property from what is on screen now to `value`, so interrupted
    /// springs continue from where they are instead of jumping.
    static func animate(_ layer: CALayer, _ keyPath: String, to value: CATransform3D,
                        stiffness: CGFloat, damping: CGFloat) {
        let current = (layer.presentation()?.value(forKeyPath: keyPath) as? NSValue)?.caTransform3DValue
            ?? (layer.value(forKeyPath: keyPath) as? NSValue)?.caTransform3DValue
            ?? CATransform3DIdentity
        let spring = CASpringAnimation(keyPath: keyPath)
        spring.mass = 1
        spring.stiffness = stiffness
        spring.damping = damping
        spring.fromValue = NSValue(caTransform3D: current)
        spring.toValue = NSValue(caTransform3D: value)
        spring.duration = spring.settlingDuration
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.setValue(NSValue(caTransform3D: value), forKeyPath: keyPath)
        CATransaction.commit()
        layer.add(spring, forKey: "eevee.\(keyPath)")
    }

    /// iOS-style rubber band: follows the finger, ever more reluctantly, up to `limit`.
    static func rubberBand(_ offset: CGFloat, limit: CGFloat) -> CGFloat {
        let sign: CGFloat = offset < 0 ? -1 : 1
        let x = abs(offset)
        return sign * limit * (1 - 1 / (x * 0.55 / limit + 1))
    }
}

// MARK: - Press

final class MiniPlayerPress: NSObject, UIGestureRecognizerDelegate {
    static let shared = MiniPlayerPress()
    private static var installedKey: UInt8 = 0
    private static var scaledKey: UInt8 = 0
    private var start: CGPoint = .zero

    func install(on view: UIView, scaling: UIView) {
        objc_setAssociatedObject(view, &Self.scaledKey, WeakBox(scaling), .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        guard objc_getAssociatedObject(view, &Self.installedKey) == nil else { return }
        let press = UILongPressGestureRecognizer(target: self, action: #selector(handle(_:)))
        press.minimumPressDuration = 0
        press.allowableMovement = .greatestFiniteMagnitude
        press.cancelsTouchesInView = false
        press.delaysTouchesBegan = false
        press.delaysTouchesEnded = false
        press.delegate = self
        view.addGestureRecognizer(press)
        objc_setAssociatedObject(view, &Self.installedKey, press, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
    }

    // Purely visual: never in the way of Spotify's taps, swipes and buttons.
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRequireFailureOf other: UIGestureRecognizer) -> Bool { false }
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool { false }

    private final class WeakBox: NSObject {
        weak var view: UIView?
        init(_ view: UIView) { self.view = view }
    }

    @objc private func handle(_ press: UILongPressGestureRecognizer) {
        guard let view = press.view, !UIAccessibility.isReduceMotionEnabled else { return }
        let scaled = (objc_getAssociatedObject(view, &Self.scaledKey) as? WeakBox)?.view ?? view
        let layer = scaled.layer
        let point = press.location(in: view)
        switch press.state {
        case .began:
            start = point
            MotionSpring.animate(layer, "sublayerTransform", to: Self.pressed(dx: 0, dy: 0, in: scaled),
                                 stiffness: 520, damping: 24)
        case .changed:
            // Follows the finger directly; a spring here would trail behind it.
            let target = Self.pressed(dx: point.x - start.x, dy: point.y - start.y, in: scaled)
            if layer.animation(forKey: "eevee.sublayerTransform") != nil {
                // Still swelling from the touch: keep the spring, aimed at the new shape.
                MotionSpring.animate(layer, "sublayerTransform", to: target, stiffness: 900, damping: 40)
            } else {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                layer.sublayerTransform = target
                CATransaction.commit()
            }
        default:
            // Released: a lively bounce back to rest.
            MotionSpring.animate(layer, "sublayerTransform", to: CATransform3DIdentity, stiffness: 320, damping: 14)
        }
    }

    private static func pressed(dx: CGFloat, dy: CGFloat, in view: UIView) -> CATransform3D {
        let width = max(view.bounds.width, 1)
        let base: CGFloat = 1 + min(0.045, 14 / width)
        let tx = MotionSpring.rubberBand(dx, limit: 12)
        let ty = MotionSpring.rubberBand(dy, limit: 6)
        // Stretches along the pull, thins across it, like a drop of glass.
        let pullX = abs(tx) / 12, pullY = abs(ty) / 6
        let sx = base + 0.025 * pullX - 0.012 * pullY
        let sy = base + 0.03 * pullY - 0.015 * pullX
        var transform = CATransform3DMakeTranslation(tx, ty, 0)
        transform = CATransform3DScale(transform, sx, sy, 1)
        return transform
    }
}
