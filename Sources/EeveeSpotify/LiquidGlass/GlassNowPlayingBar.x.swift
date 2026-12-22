import EeveeSpotifyC
import Orion
import UIKit
import QuartzCore

struct GlassNowPlayingBarGroup: HookGroup {}

@available(iOS 26.0, *)
enum GlassNowPlayingBar {
    static let meter = PerfMeter("Glass][NowPlayingBar")
    static var activeCard: UIView? { card }
    static var activeHost: UIView? { container?.viewIfLoaded }
    private static weak var card: UIView?
    private static weak var pane: UIVisualEffectView?
    private static weak var container: UIViewController?
    private static weak var artwork: UIView?
    private static var albumColor: UIColor?
    private static var liftKey: UInt8 = 0
    private static var managedInsetKey: UInt8 = 0
    private static var tempHiddenConnectKey: UInt8 = 0
    private static var managedProgressKey: UInt8 = 0
    private static var isAdjustingLayout = false
    private static var widthAlignmentLogged = false
    private static var platterSyncRetries = 0
    private static var lastLightSubtreeSync: CFTimeInterval = 0
    private static var lastAppliedThemeGen: UInt64 = 0
    private static var misses = 0
    private static var appearHookInstalled = false
    private static var styled: Styled?
    private static var cachedConnectCardId: ObjectIdentifier?
    private static var cachedConnectCount: Int = -1
    private static var cachedConnectItems = NSHashTable<UIView>.weakObjects()
    private static var cachedProgressCardId: ObjectIdentifier?
    private static var cachedProgressCount: Int = -1
    private static var cachedProgressViews = NSHashTable<UIView>.weakObjects()
    private static weak var lastAlignedCard: UIView?
    private static var lastAlignedTargetMinX: CGFloat = .nan
    private static var lastAlignedTargetWidth: CGFloat = .nan
    private static weak var cachedBarParentVC: UIViewController?
    private static var cachedBarParentIsContainer = false
    private static var options = UserDefaults.nowPlayingBarOptions
    private static let observer = NotificationCenter.default.addObserver(
        forName: .eeveeNowPlayingBarOptionsChanged, object: nil, queue: .main
    ) { _ in
        options = UserDefaults.nowPlayingBarOptions
        eeveeLog("[EeveeSpotify][Glass] Now playing bar options changed")
        if let container { style(container) }
    }
    private static let appearanceObserver = NotificationCenter.default.addObserver(
        forName: .eeveeAppearanceChanged, object: nil, queue: .main
    ) { _ in
        restyleForDockTransition()
        if let host = container?.viewIfLoaded {
            EeveeApplyThemeToSubtree(host)
        }
    }

    static func installAppearHook() {
        guard !appearHookInstalled else { return }
        appearHookInstalled = true
        EeveeInstallNowPlayingBarAppearHook { container in
            GlassNowPlayingBar.meter.measure { GlassNowPlayingBar.style(container) }
        }
    }

    static func restyleIfNeeded() {
        guard let container else { return }
        style(container)
    }

    static func restyleForDockTransition() {
        styled = nil
        guard let container else { return }
        style(container)
    }

    static func pointInCapsule(_ point: CGPoint, bounds: CGRect) -> Bool {
        guard bounds.contains(point) else { return false }
        let r = min(bounds.width, bounds.height) * 0.5
        guard r > 0 else { return true }
        if point.x >= bounds.minX + r && point.x <= bounds.maxX - r { return true }
        let cx = point.x < bounds.minX + r ? (bounds.minX + r) : (bounds.maxX - r)
        let cy = bounds.midY
        let dx = point.x - cx
        let dy = point.y - cy
        return dx * dx + dy * dy <= r * r
    }

    static func isEffectivelyVisible(_ view: UIView, in window: UIWindow) -> Bool {
        guard view.window === window else { return false }
        var cur: UIView? = view
        while let v = cur {
            if v.isHidden || v.alpha < 0.05 { return false }
            if v.clipsToBounds && (v.bounds.width < 1 || v.bounds.height < 1) { return false }
            if v === window { return true }
            cur = v.superview
        }
        return false
    }

    // Returns true strictly when `candidate` sits behind `target` in their lowest common ancestor's
    // subview order (e.g. an underlying playlist/search scroll view), and false when `candidate` is
    // inside `target` or belongs to a foreground overlay/sheet/drawer above `target`.
    static func isView(_ candidate: UIView, behind target: UIView) -> Bool {
        if candidate === target { return false }
        var targetPath: [(node: UIView, child: UIView?)] = []
        var cur: UIView? = target
        var prev: UIView? = nil
        while let node = cur {
            targetPath.append((node, prev))
            prev = node
            if node is UIWindow { break }
            cur = node.superview
        }

        var candCur: UIView? = candidate
        var candPrev: UIView? = nil
        while let node = candCur {
            if node === target { return false }
            if let entry = targetPath.first(where: { $0.node === node }) {
                guard let candBranch = candPrev else {
                    // `candidate` itself is an ancestor backdrop containing `target`.
                    return true
                }
                guard let targetBranch = entry.child else { return false }
                let subs = node.subviews
                guard let candIdx = subs.firstIndex(where: { $0 === candBranch }),
                      let targetIdx = subs.firstIndex(where: { $0 === targetBranch }) else {
                    return false
                }
                return candIdx < targetIdx
            }
            candPrev = node
            if node is UIWindow { break }
            candCur = node.superview
        }
        return false
    }

    static func hitTestCard(in window: UIWindow, point: CGPoint, with event: UIEvent?) -> UIView? {
        guard let host = activeHost,
              let card = activeCard,
              card.isUserInteractionEnabled,
              card.bounds.width >= 100,
              card.bounds.height >= 36,
              isEffectivelyVisible(host, in: window),
              isEffectivelyVisible(card, in: window) else {
            return nil
        }
        let ptCard = card.convert(point, from: window)
        guard pointInCapsule(ptCard, bounds: card.bounds) else { return nil }
        if let hit = card.hitTest(ptCard, with: event) {
            return hit
        }
        return card
    }

    private struct Styled: Equatable {
        let frame: CGRect
        // Visual cover rect in the card, origin and size. Spotify can put the art back on the
        // capsule edge without changing bounds; a size-only cache treats that move as a hit.
        let artwork: CGRect?
        let options: NowPlayingBarOptions
        let collapsed: Bool
        let clearGlass: Bool
        let isLight: Bool
        let targetMinX: Int
        let targetWidth: Int
    }

    // Contour gap for both square and circular cover art. Not device-checked.
    private static let artworkBreathingRoom: CGFloat = 4

    private static var tint: UIColor? {
        options.albumTint ? albumColor?.withAlphaComponent(Theme.isLight ? 0.14 : 0.2) : nil
    }

    private static var glassStyle: UIGlassEffect.Style {
        UserDefaults.tabBarOptions.useClearGlass ? .clear : .regular
    }

    static func style(_ container: UIViewController) {
        _ = observer
        _ = appearanceObserver
        self.container = container
        guard let host = container.viewIfLoaded else { return }
        host.backgroundColor = .clear

        if card?.isDescendant(of: host) != true {
            guard let found = findCard(in: host) else {
                if misses < 20 {
                    misses += 1
                    let delay: TimeInterval = misses <= 8 ? 0.03 : 0.15
                    DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak container] in
                        if let container { style(container) }
                    }
                }
                return
            }
            card = found
            misses = 0
            let intercepted = EeveeInterceptBackground(found) { [weak container] color in
                let applyColor: () -> Void = {
                    albumColor = color
                    AlbumColor.publish(color)
                    if let pane { GlassKit.tint(pane, tint, style: glassStyle) }
                    if Theme.isLight, let host = container?.viewIfLoaded {
                        lastLightSubtreeSync = CACurrentMediaTime()
                        EeveeApplyThemeToSubtree(host)
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) { [weak host] in
                            guard Theme.isLight, let host, host.window != nil else { return }
                            lastLightSubtreeSync = CACurrentMediaTime()
                            EeveeApplyThemeToSubtree(host)
                        }
                    }
                }
                if Thread.isMainThread {
                    applyColor()
                } else {
                    DispatchQueue.main.async(execute: applyColor)
                }
            }
            eeveeLog("[EeveeSpotify][Glass] Now playing card %@ %@, color %@",
                  NSStringFromClass(type(of: found)), NSCoder.string(for: found.frame), intercepted ? "intercepted" : "FAILED")
        }
        guard let card else { return }
        guard !isAdjustingLayout else { return }
        if artwork?.isDescendant(of: card) != true { artwork = findArtwork(in: card) }

        // Allow vertical translation down to the tab-bar baseline without ancestor clipping when collapsed.
        host.clipsToBounds = false
        if let win = host.window {
            var anc = host.superview
            for _ in 0..<5 {
                guard let parent = anc, !(parent is UIWindow) else { break }
                let parentMaxY = parent.convert(parent.bounds, to: win).maxY
                if parent.clipsToBounds && ((parent.bounds.height > 0 && parent.bounds.height <= 180) || parentMaxY < win.bounds.maxY - 20) {
                    parent.clipsToBounds = false
                }
                anc = parent.superview
            }
        }

        // Compute horizontal geometry synced to the tab bar platter (expanded) or inline between circles (collapsed).
        let hostW = host.bounds.width
        let useCollapsedInline = GlassDockCollapse.isCollapsed && hostW < 520
        var targetMinX: CGFloat?
        var targetWidth: CGFloat?

        if let window = host.window, hostW >= 200 {
            let hostMinXInWindow: CGFloat
            if let sup = host.superview {
                let untransformedFrame = CGRect(
                    x: host.center.x - host.bounds.width / 2,
                    y: host.center.y - host.bounds.height / 2,
                    width: host.bounds.width,
                    height: host.bounds.height
                )
                hostMinXInWindow = sup.convert(untransformedFrame, to: window).minX
            } else {
                hostMinXInWindow = host.convert(host.bounds, to: window).minX
            }

            let expectedCenteredMinX = (window.bounds.width - hostW) / 2
            let isHorizontallyTranslated = abs(hostMinXInWindow - expectedCenteredMinX) > 4

            let platterWin = GlassTabBar.currentPlatterRect(in: window)
            if useCollapsedInline {
                // Collapsed dock always uses a full comfortable span (even when the tab bar only has 2–3 tabs
                // and its expanded platter is narrow), computed in host-local coordinates so opening Spotify's
                // side settings drawer (which translates the main container right in window space) never
                // clamps targetMinX to 4pt and leaves the inline mini player stuck on the left after closing.
                let span = GlassDockCollapse.collapsedSpan(in: window, platterWin: platterWin)
                let localSpanW = min(span.width, max(140, hostW - 16))
                let spanMinXInHost = (hostW - localSpanW) / 2
                let sideReserve = GlassDockCollapse.circleDiameter(for: hostW) + GlassDockCollapse.circleGap(for: hostW)
                let inlineW = localSpanW - sideReserve * 2
                if inlineW >= 140 {
                    targetMinX = max(4, spanMinXInHost + sideReserve)
                    targetWidth = min(inlineW, hostW - (targetMinX ?? 0) - 4)
                } else {
                    targetMinX = max(4, spanMinXInHost)
                    targetWidth = min(localSpanW, hostW - 8)
                }
            } else {
                var baseMinX: CGFloat?
                var baseWidth: CGFloat?

                if let platterWin {
                    let candidateW = platterWin.width
                    let candidateMinX: CGFloat
                    if isHorizontallyTranslated && hostW < 520 {
                        candidateMinX = (hostW - candidateW) / 2
                    } else {
                        candidateMinX = platterWin.minX - hostMinXInWindow
                    }
                    if candidateW >= 150, candidateMinX >= 4, candidateMinX + candidateW <= hostW - 4 {
                        baseMinX = candidateMinX
                        baseWidth = candidateW
                    }
                } else if hostW < 520 {
                    // Cold-launch fallback matching iOS 26 floating UITabBar default horizontal inset until platter lays out.
                    baseMinX = 21
                    baseWidth = hostW - 42
                    if platterSyncRetries < 10 {
                        platterSyncRetries += 1
                        let delay: TimeInterval = platterSyncRetries <= 4 ? 0.06 : 0.18
                        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                            restyleIfNeeded()
                        }
                    }
                }

                if let bMinX = baseMinX, let bWidth = baseWidth {
                    targetMinX = bMinX
                    targetWidth = bWidth
                }
            }
        }

        // Temporarily hide Connect/Device button inside the mini player while collapsed so track title keeps generous space.
        updateConnectButtonVisibility(in: card, collapsed: useCollapsedInline)
        // Toggle mini player bottom progress bar according to user preference (hot-switched without restart).
        updateProgressBarVisibility(in: card, show: !options.hidesProgressBar)

        if let tMinX = targetMinX, let tWidth = targetWidth {
            alignCardHorizontally(card, in: host, targetMinX: tMinX, targetWidth: tWidth)
        }

        // Spotify leaves the mini player at the old tab-bar height when a banner shrinks the strip.
        // Lift the card by the same amount the glass bar grew so the usual gap is preserved.
        let lift = useCollapsedInline ? 0 : GlassTabBar.extraHeight
        let wasLifted = objc_getAssociatedObject(card, &liftKey) != nil
        if lift > 0 {
            objc_setAssociatedObject(card, &liftKey, true, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
            if card.transform.ty != -lift { card.transform = CGAffineTransform(translationX: 0, y: -lift) }
        } else if wasLifted {
            objc_setAssociatedObject(card, &liftKey, nil, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
            card.transform = .identity
        }
        let frame = card.convert(card.bounds, to: host)
        let fit = artwork.flatMap { artworkFit($0, in: card) }
        let useClearGlass = UserDefaults.tabBarOptions.useClearGlass
        let currentGlassStyle: UIGlassEffect.Style = useClearGlass ? .clear : .regular
        let now = Styled(
            frame: frame,
            artwork: fit?.cached,
            options: options,
            collapsed: useCollapsedInline,
            clearGlass: useClearGlass,
            isLight: Theme.isLight,
            targetMinX: Int((targetMinX ?? frame.minX).rounded()),
            targetWidth: Int((targetWidth ?? frame.width).rounded())
        )
        // `cached` is the placed rect (origin and size). `held` is false when that scale is missing,
        // including after Spotify lays the art back out to the edge without changing bounds.
        if now == styled, fit?.held != false, let pane, pane.superview === host, host.subviews.first === pane, pane.frame == frame,
           card.layer.cornerRadius == card.bounds.height / 2, artwork.map({ $0.layer.cornerRadius == artworkRadius($0) }) != false {
            GlassKit.tint(pane, tint, style: currentGlassStyle)
            if Theme.isLight {
                let curGen = EeveeCurrentThemeGeneration()
                if lastAppliedThemeGen != curGen {
                    lastAppliedThemeGen = curGen
                    lastLightSubtreeSync = CACurrentMediaTime()
                    EeveeApplyThemeToSubtree(host)
                }
            }
            return
        }
        styled = now
        let radius = card.bounds.height / 2
        let isFirstStyle = (pane == nil)
        let applyGlassGeometry = {
            if card.layer.cornerRadius != radius {
                card.layer.cornerRadius = radius
                card.layer.cornerCurve = .continuous
            }
            // Clipping can't live in the radius check: iPad already ships a capsule corner radius, so the
            // branch is skipped there and the artwork renders straight past the rounded corners.
            card.clipsToBounds = true

            let glass = GlassKit.pane(in: host, style: currentGlassStyle)
            pane = glass
            if let glass = pane, glass.frame != frame {
                glass.frame = frame
                glass.cornerConfiguration = .capsule()
            }
            GlassKit.tint(glass, tint, style: currentGlassStyle)
        }
        if isFirstStyle {
            UIView.performWithoutAnimation(applyGlassGeometry)
        } else {
            applyGlassGeometry()
        }

        if useCollapsedInline {
            GlassDockCollapse.syncCollapsedHostTransform()
        }
        if Theme.isLight {
            let curGen = EeveeCurrentThemeGeneration()
            if isFirstStyle || lastAppliedThemeGen != curGen {
                lastAppliedThemeGen = curGen
                lastLightSubtreeSync = CACurrentMediaTime()
                EeveeApplyThemeToSubtree(host)
            }
        }

        if let artwork {
            if let fit, !fit.held { applyArtworkInset(artwork, fit) }
            artwork.layer.cornerRadius = artworkRadius(artwork)
            artwork.layer.cornerCurve = .continuous
            artwork.clipsToBounds = true
            // Music videos can render into a non-square artwork view. Crop it to a
            // centered square before rounding so the corner radius masks the video
            // instead of stretching an ellipse over it (issue #193).
            let side = min(artwork.bounds.width, artwork.bounds.height)
            if side > 0, abs(artwork.bounds.width - artwork.bounds.height) > 1 {
                let mask = CAShapeLayer()
                let origin = CGPoint(x: (artwork.bounds.width - side) / 2,
                                     y: (artwork.bounds.height - side) / 2)
                let rect = CGRect(origin: origin, size: CGSize(width: side, height: side))
                mask.path = UIBezierPath(roundedRect: rect,
                                         cornerRadius: artworkRadius(artwork)).cgPath
                artwork.layer.mask = mask
            } else {
                artwork.layer.mask = nil
            }
        }
    }

    private static func artworkRadius(_ artwork: UIView) -> CGFloat {
        options.roundArtwork ? artwork.bounds.width / 2 : 12
    }

    private static func itemBelongsToParent(_ item: AnyObject?, parent: UIView) -> Bool {
        if item === parent { return true }
        if let guide = item as? UILayoutGuide { return guide.owningView === parent }
        return false
    }

    // Aligns the mini player card's AutoLayout leading/trailing constraints (or frame fallback) so its
    // width and horizontal margins match the Liquid Glass tab bar platter (expanded) or inline slot (collapsed).
    private static func alignCardHorizontally(_ card: UIView, in host: UIView, targetMinX: CGFloat, targetWidth: CGFloat) {
        let fastInHost = card.convert(card.bounds, to: host)
        if lastAlignedCard === card,
           abs(lastAlignedTargetMinX - targetMinX) <= 0.5,
           abs(lastAlignedTargetWidth - targetWidth) <= 0.5,
           abs(fastInHost.minX - targetMinX) <= 1.5,
           abs(fastInHost.width - targetWidth) <= 1.5 {
            return
        }

        var chain: [(child: UIView, parent: UIView)] = []
        var cur: UIView? = card
        while let child = cur, child !== host, let parent = child.superview {
            chain.append((child, parent))
            if parent === host { break }
            cur = parent
        }

        var matchedConstraints = 0
        var didMutate = false

        for (child, parent) in chain {
            // Convert target horizontal span [targetMinX, targetMinX + targetWidth] from host into parent.
            let parentOriginXInHost = parent.convert(CGPoint.zero, to: host).x
            // Skip ancestors that are already narrower than our target span (e.g., an already-inset wrapper)
            // so expanding back from collapsed or widening never clips against a narrower parent.
            guard targetMinX >= parentOriginXInHost - 1,
                  targetMinX + targetWidth <= parentOriginXInHost + parent.bounds.width + 1 else {
                continue
            }
            let leftInset = max(0, targetMinX - parentOriginXInHost)
            let rightInset = max(0, (parentOriginXInHost + parent.bounds.width) - (targetMinX + targetWidth))

            var leadingFound = false
            var trailingFound = false

            for c in parent.constraints {
                guard c.isActive, c.relation == .equal, let item1 = c.firstItem, let item2 = c.secondItem else { continue }
                let childIsFirst: Bool
                if item1 === child && itemBelongsToParent(item2, parent: parent) {
                    childIsFirst = true
                } else if item2 === child && itemBelongsToParent(item1, parent: parent) {
                    childIsFirst = false
                } else {
                    continue
                }

                let childAttr = childIsFirst ? c.firstAttribute : c.secondAttribute
                let parentAttr = childIsFirst ? c.secondAttribute : c.firstAttribute

                let isLeading = (childAttr == .leading || childAttr == .left) &&
                    (parentAttr == .leading || parentAttr == .left || parentAttr == .leadingMargin || parentAttr == .leftMargin)
                let isTrailing = (childAttr == .trailing || childAttr == .right) &&
                    (parentAttr == .trailing || parentAttr == .right || parentAttr == .trailingMargin || parentAttr == .rightMargin)
                guard isLeading || isTrailing else { continue }

                var guideLeft: CGFloat = 0
                var guideRight: CGFloat = 0
                let anchorObj = childIsFirst ? item2 : item1
                if let guide = anchorObj as? UILayoutGuide {
                    let gf = guide.layoutFrame
                    if gf.width > 100 {
                        guideLeft = gf.minX
                        guideRight = max(0, parent.bounds.width - gf.maxX)
                    }
                }

                let effLeft = max(0, leftInset - guideLeft)
                let effRight = max(0, rightInset - guideRight)
                let desired: CGFloat = isLeading
                    ? (childIsFirst ? effLeft : -effLeft)
                    : (childIsFirst ? -effRight : effRight)

                objc_setAssociatedObject(c, &managedInsetKey, true, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
                if abs(c.constant - desired) > 0.5 {
                    c.constant = desired
                    didMutate = true
                }
                matchedConstraints += 1
                if isLeading { leadingFound = true }
                if isTrailing { trailingFound = true }
            }

            // Stop at the first level that owns both leading and trailing edges so nested wrappers don't double-inset.
            if leadingFound && trailingFound {
                break
            }
        }

        if didMutate {
            isAdjustingLayout = true
            host.setNeedsLayout()
            host.layoutIfNeeded()
            isAdjustingLayout = false
        }

        // Frame-based fallback if AutoLayout did not match or didn't move the card to the desired horizontal span.
        let currentInHost = card.convert(card.bounds, to: host)
        if matchedConstraints < 2 || abs(currentInHost.minX - targetMinX) > 1.5 || abs(currentInHost.width - targetWidth) > 1.5 {
            if let sup = card.superview {
                let targetInSupMinX = sup.convert(CGPoint(x: targetMinX, y: 0), from: host).x
                let targetInSupMaxX = sup.convert(CGPoint(x: targetMinX + targetWidth, y: 0), from: host).x
                let newW = max(140, targetInSupMaxX - targetInSupMinX)
                var f = card.frame
                if abs(f.origin.x - targetInSupMinX) > 0.5 || abs(f.size.width - newW) > 0.5 {
                    f.origin.x = targetInSupMinX
                    f.size.width = newW
                    isAdjustingLayout = true
                    card.frame = f
                    card.layoutIfNeeded()
                    isAdjustingLayout = false
                }
            }
        }

        if !widthAlignmentLogged {
            widthAlignmentLogged = true
            let finalInHost = card.convert(card.bounds, to: host)
            eeveeLog("[EeveeSpotify][Glass] Now playing bar aligned: target=(%.1f, w=%.1f) actual=(%.1f, w=%.1f) constraints=%d",
                     targetMinX, targetWidth, finalInHost.minX, finalInHost.width, matchedConstraints)
        }
        lastAlignedCard = card
        lastAlignedTargetMinX = targetMinX
        lastAlignedTargetWidth = targetWidth
    }

    private static func descendantViewCount(of root: UIView) -> Int {
        var count = 0
        var queue = root.subviews
        var idx = 0
        while idx < queue.count {
            let v = queue[idx]
            idx += 1
            count += 1
            if !v.subviews.isEmpty {
                queue += v.subviews
            }
        }
        return count
    }

    private static func updateConnectButtonVisibility(in card: UIView, collapsed: Bool) {
        // Respect user's permanent "Hide device button" setting when expanding back.
        let userHidesConnect = options.hideConnect
        let cid = ObjectIdentifier(card)
        let viewCount = descendantViewCount(of: card)
        let items: [UIView]
        if cachedConnectCardId == cid && cachedConnectCount == viewCount {
            items = cachedConnectItems.allObjects
        } else {
            cachedConnectCardId = cid
            cachedConnectCount = viewCount
            cachedConnectItems.removeAllObjects()
            var found: [UIView] = []
            var queue = [card]
            var idx = 0
            while idx < queue.count {
                let view = queue[idx]
                idx += 1
                let name = NSStringFromClass(type(of: view))
                if name.contains("InformationContainer") { continue }
                if name.contains("ConnectButtonView") || name.contains("ConnectStateView") {
                    var item = view
                    while let parent = item.superview, parent !== card, !(parent is UIStackView) { item = parent }
                    if item.superview === card { item = view }
                    if !cachedConnectItems.contains(item) {
                        cachedConnectItems.add(item)
                        found.append(item)
                    }
                    continue
                }
                if !view.subviews.isEmpty {
                    queue += view.subviews
                }
            }
            items = found
        }

        for item in items {
            if collapsed {
                if !item.isHidden {
                    objc_setAssociatedObject(item, &tempHiddenConnectKey, true, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
                    item.isHidden = true
                    item.alpha = 0
                }
            } else if !userHidesConnect, objc_getAssociatedObject(item, &tempHiddenConnectKey) != nil {
                objc_setAssociatedObject(item, &tempHiddenConnectKey, nil, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
                item.isHidden = false
                item.alpha = 1
            }
        }
    }

    private static func isMiniPlayerProgressView(_ view: UIView, in card: UIView) -> Bool {
        if view === card || view is UIVisualEffectView { return false }
        let lowerCls = NSStringFromClass(type(of: view)).lowercased()
        if view is UIProgressView
            || lowerCls.contains("slidernowplaying")
            || lowerCls.contains("progress")
            || lowerCls.contains("scrubber") {
            return true
        }
        let isContentLeaf = (view is UILabel) || (view is UIImageView) || (view is UIButton) || (view is UIControl)
        let size = view.bounds.size
        if !isContentLeaf, size.height > 0.25, size.height <= 6.5, size.width >= 1.0 {
            let inCard = view.convert(view.bounds, to: card)
            if inCard.maxY >= card.bounds.maxY - 12.0 {
                return true
            }
        }
        return false
    }

    private static func updateProgressBarVisibility(in card: UIView, show: Bool) {
        let cid = ObjectIdentifier(card)
        let viewCount = (cachedConnectCardId == cid) ? cachedConnectCount : descendantViewCount(of: card)
        let views: [UIView]
        if cachedProgressCardId == cid && cachedProgressCount == viewCount {
            views = cachedProgressViews.allObjects
        } else {
            cachedProgressCardId = cid
            cachedProgressCount = viewCount
            cachedProgressViews.removeAllObjects()
            var found: [UIView] = []
            var queue = card.subviews
            var idx = 0
            while idx < queue.count {
                let view = queue[idx]
                idx += 1
                if isMiniPlayerProgressView(view, in: card) {
                    cachedProgressViews.add(view)
                    found.append(view)
                    continue
                }
                if !view.subviews.isEmpty {
                    queue += view.subviews
                }
            }
            views = found
        }

        for view in views {
            if show {
                if objc_getAssociatedObject(view, &managedProgressKey) != nil {
                    objc_setAssociatedObject(view, &managedProgressKey, nil, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
                    if view.isHidden { view.isHidden = false }
                    if view.alpha < 1 { view.alpha = 1 }
                }
            } else {
                if objc_getAssociatedObject(view, &managedProgressKey) == nil {
                    objc_setAssociatedObject(view, &managedProgressKey, true, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
                }
                if !view.isHidden { view.isHidden = true }
                if view.alpha != 0 { view.alpha = 0 }
            }
        }
    }

    // Issue #188, Spotify 9.1 (9.1.84 NowPlaying_BarImpl symbols). Not run in Spotify; no UI harness,
    // and the cover hierarchy was not re-checked on a device. `findArtwork`'s square is scaled about
    // Spotify's center so square and circular modes share one inset — writing the frame would crop it,
    // and the scale is absolute so a repeat does not shrink again. Zero bounds and other transforms wait.
    private struct ArtworkFit {
        let cached: CGRect
        let held: Bool
        let scale: CGFloat?
    }

    private static func artworkFit(_ artwork: UIView, in card: UIView) -> ArtworkFit {
        let live = artwork.convert(artwork.bounds, to: card)
        guard canInset(artwork, card: card), let layout = layoutRect(artwork, in: card),
              let side = fittedArtworkSide(layout, in: card.bounds) else {
            return ArtworkFit(cached: live, held: true, scale: nil)
        }
        let source = max(artwork.bounds.width, artwork.bounds.height)
        let scale = min(1, side / source)
        let visualW = artwork.bounds.width * scale
        let visualH = artwork.bounds.height * scale
        let target = CGRect(
            x: layout.midX - visualW / 2, y: layout.midY - visualH / 2, width: visualW, height: visualH
        )
        // Scale is absolute, so "already applied" survives a repeat pass. A dropped scale fails this
        // even when the fitted rect (and the bounds) did not change.
        let scaleHeld = uniformScale(artwork.transform).map { abs($0 - scale) < 0.002 } ?? false
        return ArtworkFit(cached: target, held: scaleHeld && rectNear(live, target), scale: scale)
    }

    private static func applyArtworkInset(_ artwork: UIView, _ fit: ArtworkFit) {
        guard let scale = fit.scale, scale > 0, scale.isFinite else { return }
        if let current = uniformScale(artwork.transform), abs(current - scale) < 0.002 { return }
        let next: CGAffineTransform = abs(scale - 1) < 0.01 ? .identity : CGAffineTransform(scaleX: scale, y: scale)
        guard artwork.transform != next else { return }
        UIView.performWithoutAnimation { artwork.transform = next }
    }

    private static func canInset(_ artwork: UIView, card: UIView) -> Bool {
        let anchor = artwork.layer.anchorPoint
        guard abs(anchor.x - 0.5) < 0.02, abs(anchor.y - 0.5) < 0.02,
              artwork.bounds.width > 1, artwork.bounds.height > 1,
              card.bounds.width > 1, card.bounds.height > 1,
              artwork.superview != nil,
              uniformScale(artwork.transform) != nil,
              !isAnimatingLayout(artwork) else { return false }
        return true
    }

    // Center and bounds ignore a pure scale, so this stays Spotify's slot across passes.
    private static func layoutRect(_ artwork: UIView, in card: UIView) -> CGRect? {
        guard let superview = artwork.superview else { return nil }
        let center = superview.convert(artwork.center, to: card)
        let size = artwork.bounds.size
        return CGRect(x: center.x - size.width / 2, y: center.y - size.height / 2, width: size.width, height: size.height)
    }

    private static func fittedArtworkSide(_ layout: CGRect, in card: CGRect) -> CGFloat? {
        let room = artworkBreathingRoom
        guard layout.width > 1, layout.height > 1, card.width > 1, card.height > room * 2 + 16 else { return nil }
        let side = largestArtworkSide(layout, in: card, room: room)
        guard side >= 16 else { return nil }
        return side
    }

    private static func largestArtworkSide(_ layout: CGRect, in card: CGRect, room: CGFloat) -> CGFloat {
        let source = min(layout.width, layout.height)
        let cx = layout.midX
        let cy = layout.midY
        let vertical = min(cy - room, card.height - room - cy) * 2
        let cap = min(source, max(0, vertical), card.height - room * 2)
        guard cap > 0 else { return 0 }
        if artworkFits(cap, center: CGPoint(x: cx, y: cy), in: card, room: room) { return cap }
        var lo: CGFloat = 0
        var hi = cap
        while hi - lo > 0.25 {
            let mid = (lo + hi) / 2
            if artworkFits(mid, center: CGPoint(x: cx, y: cy), in: card, room: room) { lo = mid } else { hi = mid }
        }
        return lo
    }

    private static func artworkFits(_ side: CGFloat, center: CGPoint, in card: CGRect, room: CGFloat) -> Bool {
        let half = side / 2
        let left = center.x - half
        let right = center.x + half
        let top = center.y - half
        let bottom = center.y + half
        if top < room || bottom > card.height - room || left < room || right > card.width - room { return false }
        let radius = card.height / 2
        let inner = radius - room
        guard inner > 0 else { return false }
        let capLeft = radius
        let capRight = card.width - radius
        for x in [left, right] {
            for y in [top, bottom] {
                if x >= capLeft && x <= capRight { continue }
                let capX = x < capLeft ? capLeft : capRight
                let dx = x - capX
                let dy = y - radius
                if dx * dx + dy * dy > inner * inner { return false }
            }
        }
        return true
    }

    private static func uniformScale(_ transform: CGAffineTransform) -> CGFloat? {
        guard abs(transform.b) < 0.001, abs(transform.c) < 0.001,
              abs(transform.tx) < 0.001, abs(transform.ty) < 0.001,
              transform.a > 0, abs(transform.a - transform.d) < 0.001 else { return nil }
        return transform.a
    }

    private static func isAnimatingLayout(_ view: UIView) -> Bool {
        guard let keys = view.layer.animationKeys() else { return false }
        return keys.contains { $0 == "position" || $0 == "bounds" || $0.hasPrefix("transform") }
    }

    private static func rectNear(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) < 1 && abs(a.minY - b.minY) < 1
            && abs(a.width - b.width) < 1 && abs(a.height - b.height) < 1
    }

    static func isNowPlayingBarContainerVC(_ vc: UIViewController) -> Bool {
        if cachedBarParentVC === vc {
            return cachedBarParentIsContainer
        }
        let match = NSStringFromClass(type(of: vc)).contains("NowPlayingBarContainer")
        cachedBarParentVC = vc
        cachedBarParentIsContainer = match
        return match
    }

    // The iPad bar is taller than the iPhone one, so a fixed 32...56pt window misses its artwork entirely.
    // The bar's own height is the limit instead, and the leftmost qualifying view wins.
    private static func findArtwork(in card: UIView) -> UIView? {
        let limit = card.bounds.height
        guard limit > 0 else { return nil }
        // Prefer a square artwork view; fall back to a non-square one (e.g. a
        // music-video surface) only when no square candidate exists (#193).
        var bestSquare: UIView?
        var bestSquareMinX = CGFloat.greatestFiniteMagnitude
        var bestAny: UIView?
        var bestAnyMinX = CGFloat.greatestFiniteMagnitude
        var queue = card.subviews
        while !queue.isEmpty {
            let view = queue.removeFirst()
            queue += view.subviews
            let size = view.bounds.size
            guard size.width >= 24, size.height >= 24 else { continue }
            let minX = view.convert(view.bounds, to: card).minX
            guard minX < card.bounds.width / 3 else { continue }
            let isSquare = abs(size.width - size.height) < 1
            let withinLimit = size.width <= limit && size.height <= limit
            if isSquare && withinLimit {
                if minX < bestSquareMinX {
                    bestSquareMinX = minX
                    bestSquare = view
                }
            } else if size.width <= limit * 2 && size.height <= limit * 2 {
                if minX < bestAnyMinX {
                    bestAnyMinX = minX
                    bestAny = view
                }
            }
        }
        return bestSquare ?? bestAny
    }

    private static func findCard(in root: UIView) -> UIView? {
        var best: UIView?
        var bestArea: CGFloat = 0
        var queue = [root]
        while !queue.isEmpty {
            let view = queue.removeFirst()
            queue += view.subviews
            guard !(view is UIVisualEffectView) else { continue }
            let hasOpaqueViewBg = view.backgroundColor?.isOpaqueish == true
            let hasOpaqueLayerBg = view.layer.backgroundColor.map { $0.alpha > 0.5 } ?? false
            guard hasOpaqueViewBg || hasOpaqueLayerBg else { continue }
            let size = view.bounds.size
            guard size.width >= 200, size.height >= 40, size.height <= 160,
                  root.bounds.contains(view.convert(view.bounds, to: root)) else { continue }
            if size.width * size.height > bestArea {
                bestArea = size.width * size.height
                best = view
            }
        }
        return best
    }
}

class GlassNowPlayingBarContainerHook: ClassHook<UIViewController> {
    typealias Group = GlassNowPlayingBarGroup
    static let targetName = "_TtC18NowPlaying_BarImpl36NowPlayingBarContainerViewController"

    func viewDidLayoutSubviews() {
        orig.viewDidLayoutSubviews()
        guard #available(iOS 26.0, *) else { return }
        GlassNowPlayingBar.meter.measure { GlassNowPlayingBar.style(target) }
    }
}

class GlassNowPlayingBarHook: ClassHook<UIViewController> {
    typealias Group = GlassNowPlayingBarGroup
    static let targetName = "_TtC18NowPlaying_BarImpl27NowPlayingBarViewController"

    func viewDidLayoutSubviews() {
        orig.viewDidLayoutSubviews()
        guard #available(iOS 26.0, *), let container = target.parent,
              GlassNowPlayingBar.isNowPlayingBarContainerVC(container) else { return }
        GlassNowPlayingBar.meter.measure { GlassNowPlayingBar.style(container) }
    }
}
