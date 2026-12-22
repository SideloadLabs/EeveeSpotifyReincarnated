import EeveeSpotifyC
import Orion
import QuartzCore
import UIKit

struct GlassDockCollapseGroup: HookGroup {}

// Apple Music-style scroll-to-collapse dock:
// Scrolling down (swiping up) on compact screens collapses the bottom tab bar into left (Home) and
// right (Search) circular Liquid Glass buttons, while smoothly lowering and narrowing the Liquid Glass
// Now Playing bar inline between them so both bars fuse into a single floating row.
@available(iOS 26.0, *)
final class GlassCircleButton: UIControl {
    private let glassView: UIVisualEffectView
    private let iconView: UIImageView
    private var lastTint: UIColor?
    private var lastClearGlass: Bool?

    init(symbolName: String) {
        let clear = UserDefaults.tabBarOptions.useClearGlass
        let effect = UIGlassEffect(style: clear ? .clear : .regular)
        effect.isInteractive = true
        self.glassView = UIVisualEffectView(effect: effect)
        self.lastClearGlass = clear

        let cfg = UIImage.SymbolConfiguration(pointSize: 20, weight: .medium)
        self.iconView = UIImageView(image: UIImage(systemName: symbolName, withConfiguration: cfg))
        super.init(frame: CGRect(x: 0, y: 0, width: 56, height: 56))

        clipsToBounds = false
        EeveeMarkGlassOwnView(self)
        EeveeMarkGlassOwnView(glassView)
        glassView.isUserInteractionEnabled = false
        glassView.accessibilityElementsHidden = true
        addSubview(glassView)

        iconView.contentMode = .center
        iconView.isUserInteractionEnabled = false
        iconView.tintColor = .white
        addSubview(iconView)

        applyAppearance(style: Theme.targetInterfaceStyle, tint: nil, clearGlass: clear)
    }

    required init?(coder: NSCoder) { nil }

    func applyAppearance(style: UIUserInterfaceStyle, tint: UIColor?, clearGlass: Bool) {
        overrideUserInterfaceStyle = style
        glassView.overrideUserInterfaceStyle = style
        iconView.tintColor = (style == .light) ? UIColor(white: 0.08, alpha: 1) : .white

        if lastTint != tint || lastClearGlass != clearGlass {
            lastTint = tint
            lastClearGlass = clearGlass
            let effect = UIGlassEffect(style: clearGlass ? .clear : .regular)
            effect.isInteractive = true
            effect.tintColor = tint
            glassView.effect = effect
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        glassView.frame = bounds
        glassView.cornerConfiguration = .capsule()
        iconView.frame = bounds
    }

    override var isHighlighted: Bool {
        didSet {
            guard isHighlighted != oldValue else { return }
            UIView.animate(
                withDuration: 0.18,
                delay: 0,
                usingSpringWithDamping: 0.75,
                initialSpringVelocity: 0.5,
                options: [.allowUserInteraction, .beginFromCurrentState]
            ) {
                self.transform = self.isHighlighted ? CGAffineTransform(scaleX: 0.90, y: 0.90) : .identity
            }
        }
    }
}

@available(iOS 26.0, *)
final class GlassCollapsedDockOverlayView: UIView {
    let homeButton = GlassCircleButton(symbolName: "house.fill")
    let searchButton = GlassCircleButton(symbolName: "magnifyingglass")
    weak var ownerTabBar: UITabBar?

    init(tabBar: UITabBar) {
        self.ownerTabBar = tabBar
        super.init(frame: tabBar.frame)
        backgroundColor = .clear
        clipsToBounds = false
        alpha = 0
        isHidden = true
        EeveeMarkGlassOwnView(self)
        overrideUserInterfaceStyle = Theme.targetInterfaceStyle

        homeButton.addTarget(self, action: #selector(handleHomeTap), for: .touchUpInside)
        searchButton.addTarget(self, action: #selector(handleSearchTap), for: .touchUpInside)
        addSubview(homeButton)
        addSubview(searchButton)
    }

    required init?(coder: NSCoder) { nil }

    @objc private func handleHomeTap() {
        GlassDockCollapse.setCollapsed(false, animated: true)
        GlassTabBar.triggerTab(search: false)
    }

    @objc private func handleSearchTap() {
        GlassDockCollapse.setCollapsed(false, animated: true)
        GlassTabBar.triggerTab(search: true)
    }

    // Left/Right circle buttons handle their own taps; the center region forwards taps and horizontal
    // swipe-to-skip gestures directly to the lowered inline Now Playing bar (whose translated frame
    // extends below its own parent's original bounds).
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard GlassDockCollapse.isCollapsed, alpha >= GlassDockCollapse.visibleAlphaThreshold, !isHidden else { return nil }

        let ptHome = convert(point, to: homeButton)
        if homeButton.point(inside: ptHome, with: event) {
            return homeButton
        }

        let ptSearch = convert(point, to: searchButton)
        if searchButton.point(inside: ptSearch, with: event) {
            return searchButton
        }

        if let win = window {
            let ptWin = convert(point, to: win)
            if let cardHit = GlassNowPlayingBar.hitTestCard(in: win, point: ptWin, with: event) {
                return cardHit
            }
        }

        if let npHost = GlassNowPlayingBar.activeHost,
           npHost.window === window, !npHost.isHidden, npHost.alpha > GlassDockCollapse.visibleAlphaThreshold {
            let ptNP = convert(point, to: npHost)
            if npHost.bounds.contains(ptNP), let hit = npHost.hitTest(ptNP, with: event) {
                return hit
            }
        }
        return nil
    }
}

@available(iOS 26.0, *)
enum GlassDockCollapse {
    private final class ScrollTracker {
        var lastOffsetY: CGFloat?
        var accumDeltaY: CGFloat = 0
    }

    // Collapse is a compact-width behavior; at or above this window width
    // the full tab bar always stays.
    private static let compactWidthLimit: CGFloat = 520
    // Alpha at or below this counts as not visible for hit purposes.
    static let visibleAlphaThreshold: CGFloat = 0.05

    static private(set) var isCollapsed = false
    static var currentOverlay: GlassCollapsedDockOverlayView? { activeOverlay }
    private static var lastToggleTime: CFTimeInterval = 0
    private static var overlayKey: UInt8 = 0
    private static var trackerKey: UInt8 = 0
    private static weak var activeOverlay: GlassCollapsedDockOverlayView?

    static var isEnabled: Bool {
        LiquidGlass.launchOptions.enabled && UserDefaults.tabBarOptions.collapseOnScroll
    }

    static func circleDiameter(for width: CGFloat) -> CGFloat {
        width <= 395 ? 52 : 56
    }

    static func circleGap(for width: CGFloat) -> CGFloat {
        width <= 395 ? 8 : 10
    }

    // Standard full horizontal span for the fused collapsed row, independent of how narrow
    // a 2- or 3-tab expanded platter becomes on iOS 26/27.
    static func collapsedSpan(in window: UIWindow, platterWin: CGRect?) -> (minX: CGFloat, width: CGFloat) {
        let screenW = window.bounds.width
        let standardInset: CGFloat = 21
        let standardW = max(200, screenW - standardInset * 2)
        if let p = platterWin, p.width >= standardW - 2, p.minX >= 8, p.maxX <= screenW - 8 {
            return (p.minX, p.width)
        }
        return (standardInset, standardW)
    }

    static func ensureOverlayOnTop(in container: UIView) {
        guard let overlay = activeOverlay, overlay.superview === container else { return }
        if container.subviews.last !== overlay {
            container.bringSubviewToFront(overlay)
        }
    }

    static func hitTestCircleButtons(in window: UIWindow, point: CGPoint, with event: UIEvent?) -> UIView? {
        guard isCollapsed,
              let overlay = activeOverlay,
              GlassNowPlayingBar.isEffectivelyVisible(overlay, in: window) else {
            return nil
        }
        for button in [overlay.homeButton, overlay.searchButton] where button.isUserInteractionEnabled && !button.isHidden && button.alpha >= 0.05 {
            let ptBtn = button.convert(point, from: window)
            if GlassNowPlayingBar.pointInCapsule(ptBtn, bounds: button.bounds) {
                return button
            }
        }
        return nil
    }

    static func refreshTint() {
        guard let overlay = activeOverlay else { return }
        let style = Theme.targetInterfaceStyle
        let tabOptions = UserDefaults.tabBarOptions
        let tintAlpha: CGFloat = Theme.isLight ? 0.14 : 0.2
        let tint = tabOptions.albumTint == true ? AlbumColor.current?.withAlphaComponent(tintAlpha) : nil
        let clearGlass = tabOptions.useClearGlass
        overlay.overrideUserInterfaceStyle = style
        overlay.homeButton.applyAppearance(style: style, tint: tint, clearGlass: clearGlass)
        overlay.searchButton.applyAppearance(style: style, tint: tint, clearGlass: clearGlass)
    }

    @discardableResult
    private static func ensureOverlay(for tabBar: UITabBar) -> GlassCollapsedDockOverlayView? {
        guard let container = tabBar.superview else { return nil }
        let overlay: GlassCollapsedDockOverlayView
        if let existing = objc_getAssociatedObject(tabBar, &overlayKey) as? GlassCollapsedDockOverlayView {
            overlay = existing
        } else {
            overlay = GlassCollapsedDockOverlayView(tabBar: tabBar)
            objc_setAssociatedObject(tabBar, &overlayKey, overlay, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        }
        overlay.ownerTabBar = tabBar
        activeOverlay = overlay
        if overlay.superview !== container {
            container.insertSubview(overlay, aboveSubview: tabBar)
        } else if container.subviews.last !== overlay {
            container.bringSubviewToFront(overlay)
        }
        refreshTint()
        return overlay
    }

    // The tab bar's frame with its transform (collapse scale) undone, in
    // its superview's coordinates: center and bounds size are unaffected
    // by the transform, frame is not.
    private static func untransformedFrame(of tabBar: UITabBar) -> CGRect {
        CGRect(
            x: tabBar.center.x - tabBar.bounds.width / 2,
            y: tabBar.center.y - tabBar.bounds.height / 2,
            width: tabBar.bounds.width,
            height: tabBar.bounds.height
        )
    }

    static func updateOverlayLayout(in window: UIWindow) {
        if isCollapsed && window.bounds.width >= compactWidthLimit {
            setCollapsed(false, animated: false)
            return
        }
        guard let tabBar = GlassTabBar.activeNativeTabBar(in: window),
              let overlay = ensureOverlay(for: tabBar) else { return }

        let platterWin = GlassTabBar.currentPlatterRect(in: window)
        let untransformedTabFrame = untransformedFrame(of: tabBar)
        if overlay.frame != untransformedTabFrame {
            overlay.frame = untransformedTabFrame
        }

        let dia = circleDiameter(for: window.bounds.width)
        let span = collapsedSpan(in: window, platterWin: platterWin)
        let fallbackMidY = platterWin?.midY
            ?? (tabBar.superview?.convert(untransformedTabFrame, to: window).midY ?? (window.bounds.height - 54))
        // Keep horizontal circle centers in overlay-local coordinates so opening Spotify's side
        // settings drawer (which shifts the main container right by ~350pt in window space) never
        // pulls the buttons to the left edge or offscreen.
        let midYInOverlay = overlay.convert(CGPoint(x: window.bounds.midX, y: fallbackMidY), from: window).y
        let midY = (midYInOverlay >= 0 && midYInOverlay <= overlay.bounds.height) ? midYInOverlay : overlay.bounds.midY
        let overlayW = overlay.bounds.width
        // Total horizontal padding kept inside the overlay: the span never
        // comes closer than half of this to either edge, and never shrinks
        // below the two circles plus the same padding.
        let spanPadding: CGFloat = 16
        let localSpanW = min(span.width, max(dia * 2 + spanPadding, overlayW - spanPadding))
        let localMinX = (overlayW - localSpanW) / 2
        let localMaxX = localMinX + localSpanW

        let circleBounds = CGRect(x: 0, y: 0, width: dia, height: dia)
        if overlay.homeButton.bounds != circleBounds { overlay.homeButton.bounds = circleBounds }
        overlay.homeButton.center = CGPoint(x: localMinX + dia / 2, y: midY)

        if overlay.searchButton.bounds != circleBounds { overlay.searchButton.bounds = circleBounds }
        overlay.searchButton.center = CGPoint(x: localMaxX - dia / 2, y: midY)
    }

    private static func collapsedTransform(for npHost: UIView, in window: UIWindow, platterMidY: CGFloat) -> CGAffineTransform {
        let refView = GlassNowPlayingBar.activeCard ?? npHost
        let curMidY = refView.convert(CGPoint(x: refView.bounds.midX, y: refView.bounds.midY), to: window).y
        let cardTy = (refView !== npHost) ? refView.transform.ty : 0
        let baseMidY = curMidY - npHost.transform.ty - cardTy
        let deltaY = platterMidY - baseMidY
        if deltaY > 6 && deltaY < 160 {
            return CGAffineTransform(translationX: 0, y: deltaY)
        }
        return .identity
    }

    private static func resolvedPlatterMidY(in window: UIWindow, tabBar: UITabBar) -> CGFloat? {
        let minValidY = window.bounds.height * 0.72
        let maxValidY = window.bounds.height - 20
        if let p = GlassTabBar.currentPlatterRect(in: window), p.height >= 30,
           p.midY >= minValidY, p.midY <= maxValidY {
            return p.midY
        }
        guard tabBar.bounds.height >= 36 else { return nil }
        let untransformed = untransformedFrame(of: tabBar)
        let inWin = tabBar.superview?.convert(untransformed, to: window) ?? tabBar.convert(tabBar.bounds, to: window)
        guard inWin.midY >= minValidY, inWin.midY <= maxValidY else { return nil }
        return inWin.midY
    }

    static func syncCollapsedHostTransform() {
        guard isCollapsed,
              let npHost = GlassNowPlayingBar.activeHost,
              let window = npHost.window,
              let tabBar = GlassTabBar.activeNativeTabBar(in: window),
              let midY = resolvedPlatterMidY(in: window, tabBar: tabBar) else { return }
        let target = collapsedTransform(for: npHost, in: window, platterMidY: midY)
        if abs(npHost.transform.ty - target.ty) > 0.5 {
            npHost.transform = target
        }
    }

    static func setCollapsed(_ collapsed: Bool, animated: Bool) {
        guard let window = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene }).flatMap(\.windows).first(where: \.isKeyWindow),
              let tabBar = GlassTabBar.activeNativeTabBar(in: window) else {
            isCollapsed = false
            return
        }

        var desired = collapsed
        if desired && (window.bounds.width >= compactWidthLimit || !isEnabled) {
            desired = false
        }

        // Only fuse when the mini player is actually visible; otherwise keep the full tab bar intact.
        let npHost = GlassNowPlayingBar.activeHost
        if desired {
            guard let npHost, npHost.window === window, !npHost.isHidden, npHost.alpha > visibleAlphaThreshold,
                  npHost.bounds.height >= 36 else { return }
        }

        guard isCollapsed != desired else { return }

        // Capture a fresh expanded platter center right before collapsing (works regardless of tab count: 2, 3, 4, or 5 tabs).
        let targetMidY: CGFloat?
        if desired {
            guard let midY = resolvedPlatterMidY(in: window, tabBar: tabBar) else { return }
            targetMidY = midY
        } else {
            targetMidY = resolvedPlatterMidY(in: window, tabBar: tabBar)
        }

        isCollapsed = desired
        lastToggleTime = CACurrentMediaTime()

        guard let overlay = ensureOverlay(for: tabBar) else {
            isCollapsed = false
            return
        }
        updateOverlayLayout(in: window)

        let targetNPTransform: CGAffineTransform
        if desired, let npHost, npHost.window === window, let targetMidY {
            targetNPTransform = collapsedTransform(for: npHost, in: window, platterMidY: targetMidY)
        } else {
            targetNPTransform = .identity
        }

        if desired {
            overlay.isHidden = false
            if overlay.alpha < visibleAlphaThreshold {
                overlay.homeButton.transform = CGAffineTransform(scaleX: 0.68, y: 0.68)
                overlay.searchButton.transform = CGAffineTransform(scaleX: 0.68, y: 0.68)
            }
        } else {
            // Unhide the system tab bar before animating it back in.
            tabBar.isHidden = false
        }

        let applyState = {
            if desired {
                tabBar.alpha = 0
                tabBar.transform = CGAffineTransform(scaleX: 0.90, y: 0.84)
                tabBar.isUserInteractionEnabled = false

                overlay.alpha = 1
                overlay.homeButton.transform = .identity
                overlay.searchButton.transform = .identity
            } else {
                tabBar.alpha = 1
                tabBar.transform = .identity
                tabBar.isUserInteractionEnabled = true

                overlay.alpha = 0
                overlay.homeButton.transform = CGAffineTransform(scaleX: 0.68, y: 0.68)
                overlay.searchButton.transform = CGAffineTransform(scaleX: 0.68, y: 0.68)
            }

            if let npHost, npHost.window === window {
                GlassNowPlayingBar.restyleForDockTransition()
                if npHost.transform != targetNPTransform {
                    npHost.transform = targetNPTransform
                }
                if desired, npHost.layer.zPosition < 1 {
                    npHost.layer.zPosition = 1
                }
            }
        }

        if animated {
            UIView.animate(
                withDuration: 0.44,
                delay: 0,
                usingSpringWithDamping: 0.80,
                initialSpringVelocity: 0.35,
                options: [.allowUserInteraction, .beginFromCurrentState],
                animations: applyState
            ) { _ in
                if isCollapsed {
                    // Explicitly hide the tab bar after fade-out so iOS 26/27 UITabBar glass layers
                    // never leak or overlap the collapsed mini player (especially after tab count changes).
                    tabBar.isHidden = true
                    tabBar.alpha = 0
                } else {
                    overlay.isHidden = true
                    tabBar.isHidden = false
                }
            }
        } else {
            UIView.performWithoutAnimation(applyState)
            if isCollapsed {
                tabBar.isHidden = true
                tabBar.alpha = 0
            } else {
                overlay.isHidden = true
                tabBar.isHidden = false
            }
        }
    }

    static func handleScroll(_ sv: UIScrollView, offset: CGPoint) {
        guard isEnabled, !(sv is UITextView) else { return }
        guard sv.isDragging || sv.isTracking || sv.isDecelerating else { return }
        guard sv.contentSize.height > sv.bounds.height + 120 else { return }
        guard let win = sv.window, win.bounds.width < compactWidthLimit else { return }
        guard sv.bounds.height >= win.bounds.height * 0.45 else { return }
        guard win.rootViewController?.presentedViewController == nil else { return }
        guard GlassTabBar.isTabBarVisibleOnScreen(in: win) else {
            if isCollapsed { setCollapsed(false, animated: false) }
            return
        }

        let tracker: ScrollTracker
        if let existing = objc_getAssociatedObject(sv, &trackerKey) as? ScrollTracker {
            tracker = existing
        } else {
            tracker = ScrollTracker()
            objc_setAssociatedObject(sv, &trackerKey, tracker, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        }

        let y = offset.y
        defer { tracker.lastOffsetY = y }
        guard let prevY = tracker.lastOffsetY else { return }

        let dy = y - prevY
        guard abs(dy) >= 0.2, abs(dy) <= 120 else { return }

        // Always expand gracefully near the top of the list.
        let relY = y + sv.adjustedContentInset.top
        if relY <= 12 {
            tracker.accumDeltaY = 0
            if isCollapsed {
                setCollapsed(false, animated: true)
            }
            return
        }

        // Ignore rubber-band bounce at the very bottom.
        let maxY = sv.contentSize.height - sv.bounds.height + sv.adjustedContentInset.bottom
        if y > maxY - 8 { return }

        if (dy > 0 && tracker.accumDeltaY < 0) || (dy < 0 && tracker.accumDeltaY > 0) {
            tracker.accumDeltaY = 0
        }
        tracker.accumDeltaY += dy

        let now = CACurrentMediaTime()
        guard now - lastToggleTime >= 0.22 else { return }

        if !isCollapsed, tracker.accumDeltaY >= 38, relY > 28 {
            tracker.accumDeltaY = 0
            setCollapsed(true, animated: true)
        } else if isCollapsed, tracker.accumDeltaY <= -28 {
            tracker.accumDeltaY = 0
            setCollapsed(false, animated: true)
        }
    }
}

class GlassDockScrollHook: ClassHook<UIScrollView> {
    typealias Group = GlassDockCollapseGroup
    static let targetName = "UIScrollView"

    func setContentOffset(_ contentOffset: CGPoint) {
        orig.setContentOffset(contentOffset)
        guard #available(iOS 26.0, *) else { return }
        if GlassTabBar.needsScrollViewBottomEdgeSync {
            GlassTabBar.syncScrollViewBottomEdge(target)
        }
        GlassDockCollapse.handleScroll(target, offset: contentOffset)
    }
}

struct GlassDockHitTestGroup: HookGroup {}

// Window-level hit-test rescue preventing taps on transformed/floating Liquid Glass dock controls
// (collapsed inline mini player, banner-lifted mini player, collapsed circle buttons, or top-extended
// glass tab bar) from passing through to underlying playlist/search track cells when ancestors clip
// hit-testing to their untransformed bounds.
@available(iOS 26.0, *)
enum GlassDockHitTestRescue {
    static var isRescuing = false

    static func resolveHit(
        in window: UIWindow,
        point: CGPoint,
        event: UIEvent?,
        defaultHit: UIView?
    ) -> UIView? {
        guard window.rootViewController?.presentedViewController == nil else {
            return defaultHit
        }

        isRescuing = true
        defer { isRescuing = false }

        // 1. Collapsed circular Home / Search buttons take precedence over everything beneath them.
        if GlassDockCollapse.isCollapsed,
           let overlay = GlassDockCollapse.currentOverlay,
           GlassNowPlayingBar.isEffectivelyVisible(overlay, in: window) {
            if defaultHit === overlay.homeButton || defaultHit === overlay.searchButton {
                return defaultHit
            }
            if let circle = GlassDockCollapse.hitTestCircleButtons(in: window, point: point, with: event) {
                if defaultHit == nil || GlassNowPlayingBar.isView(defaultHit!, behind: overlay) ||
                    (GlassTabBar.stock.map { defaultHit!.isDescendant(of: $0) } == true) {
                    return circle
                }
            }
        }

        // 2. Floating / collapsed / banner-lifted mini player pill must never pass taps through to
        // song rows behind it, while still yielding to any real foreground sheet/drawer/overlay.
        if let npHost = GlassNowPlayingBar.activeHost,
           let card = GlassNowPlayingBar.activeCard,
           card.window === window,
           npHost.window === window,
           GlassNowPlayingBar.isEffectivelyVisible(host: npHost, card: card, in: window) {
            let ptCard = card.convert(point, from: window)
            if GlassNowPlayingBar.pointInCapsule(ptCard, bounds: card.bounds) {
                if let hit = defaultHit, hit.isDescendant(of: npHost) {
                    return hit
                }
                let allowRescue: Bool = {
                    guard let hit = defaultHit else { return true }
                    if GlassDockCollapse.isCollapsed, let stock = GlassTabBar.stock, hit.isDescendant(of: stock) {
                        return true
                    }
                    if !GlassDockCollapse.isCollapsed, let stock = GlassTabBar.stock, hit === stock {
                        return true
                    }
                    return GlassNowPlayingBar.isView(hit, behind: npHost)
                }()
                if allowRescue, let rescued = GlassNowPlayingBar.hitTestCard(in: window, point: point, with: event) {
                    return rescued
                }
            }
        }

        // 3. Expanded GlassSystemTabBar protruding above a banner-shrunk stock container.
        if !GlassDockCollapse.isCollapsed,
           GlassTabBar.extraHeight > 0.5,
           let bar = GlassTabBar.activeSystemBar,
           let stock = GlassTabBar.stock,
           GlassNowPlayingBar.isEffectivelyVisible(bar, in: window) {
            let ptBar = bar.convert(point, from: window)
            if bar.bounds.contains(ptBar) {
                if let hit = defaultHit, hit.isDescendant(of: bar) {
                    return hit
                }
                if defaultHit == nil || defaultHit === stock || GlassNowPlayingBar.isView(defaultHit!, behind: stock) {
                    if let barHit = bar.hitTest(ptBar, with: event) {
                        return barHit
                    }
                }
            }
        }

        return defaultHit
    }
}

@available(iOS 26.0, *)
private extension GlassNowPlayingBar {
    static func isEffectivelyVisible(host: UIView, card: UIView, in window: UIWindow) -> Bool {
        card.isUserInteractionEnabled
            && card.bounds.width >= 100
            && card.bounds.height >= 36
            && isEffectivelyVisible(host, in: window)
            && isEffectivelyVisible(card, in: window)
    }
}

class GlassDockWindowHitTestHook: ClassHook<UIWindow> {
    typealias Group = GlassDockHitTestGroup
    static let targetName = "UIWindow"

    func hitTest(_ point: CGPoint, withEvent event: UIEvent?) -> UIView? {
        let defaultHit = orig.hitTest(point, withEvent: event)
        guard #available(iOS 26.0, *),
              target.windowLevel == .normal,
              !GlassDockHitTestRescue.isRescuing else {
            return defaultHit
        }
        return GlassDockHitTestRescue.resolveHit(
            in: target,
            point: point,
            event: event,
            defaultHit: defaultHit
        )
    }
}
