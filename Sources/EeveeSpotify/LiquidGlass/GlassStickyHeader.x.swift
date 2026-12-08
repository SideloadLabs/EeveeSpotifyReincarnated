import Orion
import UIKit

/// The compact player that pins to the top of Now Playing once you scroll down becomes a
/// floating Liquid Glass capsule. It drops in and flies out with springs tuned by how fast
/// the page is scrolled, and trails the scroll by a few points while it moves.
///
/// Spotify's layout (9.2.x): the controller's view (id now-playing-sticky-header) holds a
/// stack whose first arranged view is the card (album colour, a dim overlay and the
/// elements stack); the card collapses to zero height while hidden, so the glass lives in
/// the card and hides with it. Below it sit the progress element
/// (Components.UI.ProgressBarUnitNowPlaying) and a status bar backdrop that fades in.
struct GlassStickyHeaderGroup: HookGroup {}

class GlassStickyHeaderHook: ClassHook<UIViewController> {
    typealias Group = GlassStickyHeaderGroup
    static let targetName = "_TtC19NowPlaying_ViewImpl30StickyHeaderViewControllerImpl"

    func viewDidLayoutSubviews() {
        orig.viewDidLayoutSubviews()
        guard #available(iOS 26.0, *), let host = target.viewIfLoaded else { return }
        GlassStickyHeader.controller(for: host).layout()
    }
}

@available(iOS 26.0, *)
final class GlassStickyHeader: NSObject {
    private static var key: UInt8 = 0
    private static var logged = false

    static func controller(for host: UIView) -> GlassStickyHeader {
        if let existing = objc_getAssociatedObject(host, &key) as? GlassStickyHeader { return existing }
        let created = GlassStickyHeader(host: host)
        objc_setAssociatedObject(host, &key, created, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        return created
    }

    /// Gap between the capsule and the screen edges, and extra room inside it.
    static let sideInset: CGFloat = 10
    static let innerPadding: CGFloat = 14

    private weak var host: UIView?
    private weak var card: UIView?
    private let pane = UIVisualEffectView(effect: UIGlassEffect(style: .regular))
    private weak var scroll: UIScrollView?
    private var scrollObserver: NSKeyValueObservation?

    private var shown = false
    private var lastSnapshot: UIView?
    private var lastSnapshotFrame = CGRect.zero
    private var snapshotTime: CFTimeInterval = 0

    // Scroll speed in points per second, positive when the content moves up.
    private var lastOffset: CGFloat = 0
    private var lastOffsetTime: CFTimeInterval = 0
    private var speed: CGFloat = 0
    private var trail: CGFloat = 0
    private var settle: DispatchWorkItem?
    private var dropping = false

    private var animates: Bool { !UIAccessibility.isReduceMotionEnabled }

    private init(host: UIView) {
        self.host = host
        super.init()
        pane.isUserInteractionEnabled = false
        pane.overrideUserInterfaceStyle = .dark
        pane.cornerConfiguration = .capsule()
    }

    // MARK: Layout

    func layout() {
        guard let host, host.bounds.width > 100 else { return }
        guard let card = card ?? findCard(in: host) else { return }
        self.card = card
        if !Self.logged {
            Self.logged = true
            eeveeLog("[EeveeSpotify][Glass] Now Playing sticky header on glass")
        }

        // Spotify's own fills go; the glass carries the content.
        if card.backgroundColor != .clear { card.backgroundColor = .clear }
        for sub in card.subviews where !(sub is UIStackView) && sub !== pane && sub.alpha != 0 { sub.alpha = 0 }
        for sub in host.subviews where !(sub is UIStackView) {
            if sub.backgroundColor != .clear { sub.backgroundColor = .clear }
            sub.subviews.forEach { if $0.backgroundColor != .clear { $0.backgroundColor = .clear } }
        }
        if host.backgroundColor != .clear { host.backgroundColor = .clear }
        hideProgress(in: host)

        // Room inside the capsule: the elements are pushed in from both sides.
        if let elements = elementsStack(in: card) {
            let margins = NSDirectionalEdgeInsets(top: 0, leading: Self.innerPadding, bottom: 0, trailing: Self.innerPadding)
            if !elements.isLayoutMarginsRelativeArrangement || elements.directionalLayoutMargins != margins {
                elements.isLayoutMarginsRelativeArrangement = true
                elements.directionalLayoutMargins = margins
            }
        }

        if pane.superview !== card { card.insertSubview(pane, at: 0) }
        else if card.subviews.first !== pane { card.sendSubviewToBack(pane) }
        let left = card.convert(CGPoint.zero, to: host).x
        let frame = CGRect(x: Self.sideInset - left, y: 2,
                           width: host.bounds.width - Self.sideInset * 2, height: max(card.bounds.height - 4, 0))
        if pane.frame != frame { pane.frame = frame }
        GlassKit.tint(pane, AlbumColor.current?.withAlphaComponent(0.25))
        centerButtons(in: card)

        let visible = card.bounds.height > 20 && host.window != nil
        pane.isHidden = !visible
        if visible != shown {
            shown = visible
            visible ? didShow(card) : didHide(card)
        } else if visible, CACurrentMediaTime() - snapshotTime > 1.5, !dropping {
            remember(card)
        }
        watchScroll(from: host)
    }

    private func findCard(in host: UIView) -> UIView? {
        for case let stack as UIStackView in host.subviews {
            if let card = stack.arrangedSubviews.first(where: { $0.subviews.contains { $0 is UIStackView } }) { return card }
        }
        return nil
    }

    private func elementsStack(in card: UIView) -> UIStackView? {
        card.subviews.first(where: { $0 is UIStackView }) as? UIStackView
    }

    /// The full-width progress line under the card doesn't fit a floating capsule. Hidden on
    /// every pass, since Spotify can rebuild it.
    private func hideProgress(in host: UIView) {
        guard let unit = host.eeveeFirst(UIView.self, where: { $0.accessibilityIdentifier == "Components.UI.ProgressBarUnitNowPlaying" }) else { return }
        for view in [unit, unit.superview].compactMap({ $0 }) {
            if view.alpha != 0 { view.alpha = 0 }
            if !view.isHidden { view.isHidden = true }
        }
    }

    /// Spotify aligns the add and play buttons to its own row, not to the capsule: each
    /// button's element is shifted so the button sits on the capsule's vertical middle.
    private func centerButtons(in card: UIView) {
        guard pane.bounds.height > 20, let elements = elementsStack(in: card) else { return }
        let middle = pane.frame.midY
        for wrapper in elements.arrangedSubviews where !wrapper.isHidden {
            let controls = GlassPlaylist.collect(UIControl.self, in: wrapper).filter { !$0.isHidden && $0.bounds.height > 10 }
            guard let button = controls.max(by: { $0.bounds.height < $1.bounds.height }) else { continue }
            // Where the button would be without our shift.
            let center = button.convert(CGPoint(x: button.bounds.midX, y: button.bounds.midY), to: card).y - wrapper.transform.ty
            let shift = (middle - center).rounded(.toNearestOrAwayFromZero)
            let transform = abs(shift) < 0.5 ? .identity : CGAffineTransform(translationX: 0, y: shift)
            if wrapper.transform != transform { wrapper.transform = transform }
        }
    }

    // MARK: Scroll speed

    private func watchScroll(from host: UIView) {
        guard scroll == nil else { return }
        var node = host.superview
        while let view = node {
            let candidates = view.subviews.compactMap { $0 as? UIScrollView }.filter { $0.bounds.height > host.bounds.height * 2 }
            if let found = candidates.max(by: { $0.bounds.height < $1.bounds.height }) {
                scroll = found
                break
            }
            node = view.superview
        }
        guard let scroll else { return }
        lastOffset = scroll.contentOffset.y
        lastOffsetTime = CACurrentMediaTime()
        scrollObserver = scroll.observe(\.contentOffset) { [weak self] view, _ in
            MainActor.assumeIsolated { self?.scrolled(view.contentOffset.y) }
        }
    }

    private func scrolled(_ offset: CGFloat) {
        let now = CACurrentMediaTime()
        let dt = now - lastOffsetTime
        if dt > 0.004 {
            let instant = (offset - lastOffset) / CGFloat(dt)
            speed = dt > 0.2 ? instant : speed * 0.6 + instant * 0.4
            lastOffset = offset
            lastOffsetTime = now
        }
        guard shown, !dropping, animates, let card else { return }
        // Floats: lags a few points behind the scroll and stretches a touch at speed.
        let target = Self.rubberBand(-speed * 0.006, limit: 7)
        trail += (target - trail) * 0.35
        let stretch = 1 + min(abs(speed) / 6000, 0.04)
        var transform = CATransform3DMakeTranslation(0, trail, 0)
        transform = CATransform3DScale(transform, 1 / sqrt(stretch), stretch, 1)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        card.layer.removeAnimation(forKey: Self.springKey)
        card.layer.sublayerTransform = transform
        CATransaction.commit()
        settle?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.rest() }
        settle = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.07, execute: work)
    }

    private static let springKey = "eevee.stickyHeader.settle"

    /// Back to rest with a soft spring once the scroll stops.
    private func rest() {
        speed = 0
        trail = 0
        guard let card else { return }
        let layer = card.layer
        let from = layer.presentation()?.sublayerTransform ?? layer.sublayerTransform
        let spring = CASpringAnimation(keyPath: "sublayerTransform")
        spring.stiffness = 260
        spring.damping = 14
        spring.fromValue = NSValue(caTransform3D: from)
        spring.toValue = NSValue(caTransform3D: CATransform3DIdentity)
        spring.duration = spring.settlingDuration
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.sublayerTransform = CATransform3DIdentity
        CATransaction.commit()
        layer.add(spring, forKey: Self.springKey)
    }

    private static func rubberBand(_ offset: CGFloat, limit: CGFloat) -> CGFloat {
        let sign: CGFloat = offset < 0 ? -1 : 1
        return sign * limit * (1 - 1 / (abs(offset) * 0.55 / limit + 1))
    }

    /// 0 at rest, 1 for a hard fling.
    private var energy: CGFloat { min(abs(speed) / 3000, 1) }

    // MARK: Appearing and leaving

    private func didShow(_ card: UIView) {
        lastSnapshot?.removeFromSuperview()
        lastSnapshot = nil
        guard animates else { return }
        let k = energy
        dropping = true
        card.layer.removeAnimation(forKey: Self.springKey)
        card.layer.sublayerTransform = CATransform3DIdentity
        card.transform = CGAffineTransform(translationX: 0, y: -(card.bounds.height * 0.6 + 14 + 36 * k))
            .scaledBy(x: 0.9 - 0.05 * k, y: 0.9 - 0.05 * k)
        card.alpha = 0.3
        UIView.animate(withDuration: 0.62 - 0.1 * k, delay: 0, usingSpringWithDamping: 0.72 - 0.14 * k,
                       initialSpringVelocity: 0.6 + 2.2 * k, options: [.allowUserInteraction, .beginFromCurrentState]) {
            card.transform = .identity
        } completion: { [weak self] _ in
            self?.dropping = false
            if let card = self?.card, self?.shown == true { self?.remember(card) }
        }
        UIView.animate(withDuration: 0.18) { card.alpha = 1 }
    }

    private func didHide(_ card: UIView) {
        card.transform = .identity
        card.alpha = 1
        guard animates, let copy = lastSnapshot, let window = host?.window else { return }
        lastSnapshot = nil
        copy.frame = lastSnapshotFrame
        window.addSubview(copy)
        let k = energy
        // Flies back up under the status bar, faster when the page is flung down.
        UIView.animate(withDuration: 0.34 - 0.12 * k, delay: 0, options: [.curveEaseIn, .allowUserInteraction]) {
            copy.transform = CGAffineTransform(translationX: 0, y: -(copy.bounds.height + 20 + 30 * k)).scaledBy(x: 0.9, y: 0.9)
            copy.alpha = 0
        } completion: { _ in copy.removeFromSuperview() }
    }

    /// A still of the capsule, to fly it out after Spotify collapses the real one.
    private func remember(_ card: UIView) {
        guard let window = card.window, let copy = card.snapshotView(afterScreenUpdates: false) else { return }
        copy.isUserInteractionEnabled = false
        lastSnapshot = copy
        lastSnapshotFrame = card.convert(card.bounds, to: window)
        snapshotTime = CACurrentMediaTime()
    }
}
