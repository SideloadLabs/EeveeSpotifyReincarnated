import Darwin
import EeveeSpotifyC
import Orion
import UIKit

struct GlassTabBarGroup: HookGroup {}

// A real UITabBar over Spotify's hidden one: iOS 26 renders it as native Liquid Glass, and taps are replayed on Spotify's items.
@available(iOS 26.0, *)
final class GlassSystemTabBar: UITabBar, UITabBarDelegate {
    weak var stock: UIView?
    var sources: [GlassTabSource] = []
    var hasRevealed = false
    var isPrewarmed = false
    var prewarmedKeys: [String] = []
    var bottomSink: CGFloat = 0
    // Keys of the sources the current items were built for, so a sync whose
    // stock views were merely recreated (same tabs, new UIView identities)
    // can adopt the new views without rebuilding the items.
    var appliedSourceKeys: [String] = []
    var effectiveHideLabels = false
    private var pendingMenuSelectionIndex: Int?
    private var pendingMenuSelectionTime: CFTimeInterval = 0

    /// The tab a create-menu tap has reserved but not yet driven
    /// (the selection fires 0.25 s after the touch, once the menu
    /// has closed through the stock item). While it is pending the
    /// display must already show it: the menu closes immediately,
    /// so a sync in the gap read the container's still-current tab
    /// — the tab the menu was opened from, usually Home — and the
    /// selection indicator flashed there at speed before the
    /// reserved selection landed on the tapped tab (device report
    /// 2026-12-14). Expires shortly after the reservation fires,
    /// so a reservation that never lands (touch cancelled, scroll)
    /// only holds the display briefly.
    var pendingDisplayIndex: Int? {
        guard let pendingMenuSelectionIndex,
              CACurrentMediaTime() - pendingMenuSelectionTime < 0.6 else { return nil }
        return pendingMenuSelectionIndex
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        GlassTabBar.scheduleNarrowLabelSyncIfNeeded(for: self)
        GlassTabBar.applyGlassStyle(self)
    }

    // The create item is an action, not a page, and this bar cannot drive
    // it: its state manager is reachable only through Spotify's own Swift
    // dispatch, which nothing here can call. Where the GLASS item
    // under the touch is the create item, hand the touch itself to the
    // stock item's subtree and let Spotify's own tap handling run — the
    // real touch through UIKit's delivery, not a replayed one. All other
    // touches keep the normal glass handling.
    //
    // The gate has to be the glass item, not the stock item under the
    // point: the two bars divide the same width by different counts
    // (custom tabs join the glass side), so a point inside the stock
    // create item's frame is routinely on a different glass item — a
    // custom tab placed after the create item lies entirely inside the
    // stock create frame, and deciding from the stock layout alone made
    // every tap on it open the create menu instead (device report
    // 2026-12-02; only the long-press slide, whose touch starts
    // elsewhere, still reached the tab).
    private static var didLogHitStructure = false

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        // Only points actually inside this bar may resolve to a tab. The
        // pointInside hook below expands the stock bar's hit area to this
        // bar's frame, and probes (accessibility, gesture arbitration,
        // drag/context-menu lookups) can call hitTest with points outside
        // the bar; resolving those by x alone handed touches meant for the
        // mini player / content to a tab or the create item (device report
        // 2026-12-14: tabs switched and menus opened untouched).
        guard bounds.contains(point) else { return nil }
        if bottomSink > 0, point.y > bounds.maxY - bottomSink {
            return nil
        }
        let glassHit = super.hitTest(point, with: event)
        // A nil super hit means UIKit itself does not consider this point
        // hittable here (hidden, faded out, interaction off); do not
        // resurrect it through the geometry fallback.
        guard let glassHit else { return nil }
        guard let stock else { return glassHit }
        // The create handoff and the menu-open selection below are touch
        // side effects. A probe without a real touch event must not
        // trigger them; it only gets the plain glass hit.
        guard let event, event.type == .touches else { return glassHit }
        if !Self.didLogHitStructure {
            Self.didLogHitStructure = true
            var names: [String] = []
            var queue = subviews
            while !queue.isEmpty {
                let next = queue.removeFirst()
                names.append(NSStringFromClass(type(of: next)))
                queue += next.subviews
            }
            eeveeLog("[EeveeSpotify][Glass] hit structure: %@",
                     names.joined(separator: " | "))
        }
        let tapped = glassItemIndex(glassHit, at: point)
        if !Self.didLogGateResolution, glassHit != nil {
            Self.didLogGateResolution = true
            eeveeLog("[EeveeSpotify][Glass] gate: resolved index %d via %@ (item views %d)",
                     tapped ?? -1, Self.gateResolution, Self.gateItemViewCount)
        }
        let tappedIsCreate = tapped.map { index in
            index < sources.count && isCreateSource(sources[index])
        } ?? false
        if GlassTabBar.createMenuOpen(in: stock) {
            if tappedIsCreate {
                // Tapping create again closes the menu, through the same
                // genuine handoff as opening it.
                if let hit = GlassTabBar.createItemHit(in: stock, event: event) {
                    scheduleResync()
                    return hit
                }
            } else if let index = tapped, index < sources.count {
                // Stock behavior: tapping another tab while the menu is
                // open navigates AND closes the menu. The glass delegate
                // alone navigates but leaves the menu up (its dismissal
                // hangs off the stock item path), so give this touch to
                // the stock create item — closing the menu through
                // Spotify's own handling — and perform the tapped item's
                // action from here, as the delegate would have.
                if let hit = GlassTabBar.createItemHit(in: stock, event: event) {
                    // hitTest runs repeatedly for one touch (pointInside
                    // probes, gesture arbitration); reserve the selection
                    // once, not once per probe.
                    let now = CACurrentMediaTime()
                    if pendingMenuSelectionIndex != index || now - pendingMenuSelectionTime > 0.5 {
                        pendingMenuSelectionIndex = index
                        pendingMenuSelectionTime = now
                        let source = sources[index]
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
                            guard let self, let stock = self.stock else { return }
                            self.pendingMenuSelectionIndex = nil
                            switch source {
                            case .stock(let view):
                                let stockViews = self.sources.compactMap { entry -> UIView? in
                                    if case .stock(let view) = entry { return view } else { return nil }
                                }
                                _ = GlassTabBar.selectStockTab(view, among: stockViews)
                            case .custom(let tab):
                                CustomTabs.open(tab)
                            }
                            GlassTabBar.sync(stock)
                        }
                    }
                    scheduleResync()
                    return hit
                }
            }
            return glassHit
        }
        if tappedIsCreate,
           let hit = GlassTabBar.createItemHit(in: stock, event: event) {
            scheduleResync()
            return hit
        }
        return glassHit
    }

    // The touch now belongs to Spotify's flow; this bar's display gets
    // no callback from it, so re-sync shortly after the menu has had
    // time to open (or close) and the item's open state has settled —
    // the display reads that state in sync.
    private func scheduleResync() {
        for delay in [0.3, 0.8] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                if let stock = self?.stock { GlassTabBar.sync(stock) }
            }
        }
    }

    private func isCreateSource(_ source: GlassTabSource) -> Bool {
        guard case .stock(let view) = source else { return false }
        return GlassTabBar.isActionItem(view)
    }

    // The glass item the touch lands on: resolve the hit to the bar's
    // own item button and take its position among the item buttons —
    // the same identity the tap delegate dispatches on. The buttons
    // are collected from the whole subtree, not just the direct
    // subviews: on this iOS they sit inside an intermediate container,
    // and resolving only direct subviews found no button at all, which
    // silently disabled the create handoff (device report 2026-12-02:
    // create stopped opening). If no button is found anywhere, fall
    // back to the bar's equal division of its own width — the layout
    // UITabBar's fill positioning produces — rather than giving up.
    private static var gateResolution = ""
    private static var gateItemViewCount = -1
    private static var didLogGateResolution = false

    private func glassItemIndex(_ glassHit: UIView?, at point: CGPoint) -> Int? {
        // Identity first: walk the hit view's ancestors looking for
        // (a) an item's own view — each UITabBarItem vends its button
        // view — or (b) the item button itself. The buttons in this
        // bar are _UITabButton on this iOS (device log 2026-12-02:
        // the full subtree listing shows two mirrored sets of five,
        // and no UITabBarButton anywhere — the class-name miss that
        // silently disabled the handoff two builds ago). A button is
        // ranked among the buttons sharing its own parent, so the
        // mirrored set cannot shift the answer.
        if let glassHit, glassHit !== self {
            let itemViews = items?.map { $0.value(forKey: "view") as? UIView } ?? []
            Self.gateItemViewCount = itemViews.compactMap { $0 }.count
            var node: UIView? = glassHit
            while let current = node, current !== self {
                if let index = itemViews.firstIndex(where: { $0 === current }) {
                    Self.gateResolution = "item-view"
                    return index
                }
                if NSStringFromClass(type(of: current)) == "_UITabButton",
                   let parent = current.superview {
                    let siblings = parent.subviews
                        .filter { NSStringFromClass(type(of: $0)) == "_UITabButton" }
                        .sorted { $0.frame.minX < $1.frame.minX }
                    if siblings.count == items?.count,
                       let index = siblings.firstIndex(where: { $0 === current }) {
                        Self.gateResolution = "tab-button"
                        return index
                    }
                }
                node = current.superview
            }
        }
        // Fallback: the bar's equal division of its own width — the
        // layout UITabBar's fill positioning produces. Only for points
        // inside the bar: clamping an outside point to the nearest tab
        // is what turned touches above the bar into tab switches.
        guard bounds.contains(point), bounds.width > 0, !sources.isEmpty else { return nil }
        Self.gateResolution = "geometry"
        let segmentWidth = bounds.width / CGFloat(sources.count)
        let index = Int((point.x - bounds.minX) / segmentWidth)
        return index < sources.count ? index : nil
    }

    func tabBar(_ tabBar: UITabBar, didSelect item: UITabBarItem) {
        // Display sync assigns selectedItem itself; if that assignment (or
        // a setItems beside it) ever surfaces as a delegate call, it is not
        // a user tap and must not drive a stock selection — that feedback
        // is the selectStockTab burst seen after the create menu closed
        // (device log 2026-12-14: 9/9/~40 calls at 3-5ms intervals).
        guard !GlassTabBar.isApplyingProgrammaticSelection else { return }
        if sources.isEmpty, let stock {
            GlassTabBar.sync(stock)
        }
        guard let index = items?.firstIndex(of: item), index < sources.count else { return }
        switch sources[index] {
        case .stock(let source):
            CustomTabs.deselect()
            let stockViews = sources.compactMap { entry -> UIView? in
                if case .stock(let view) = entry { return view } else { return nil }
            }
            let selected = stockViews.contains(where: { $0 === source })
                ? GlassTabBar.selectStockTab(source, among: stockViews)
                : false
            if !selected {
                eeveeLog("[EeveeSpotify][Glass] Tab %d '%@' tap FAILED", index, item.title ?? "")
            }
        case .custom(let tab):
            CustomTabs.open(tab)
            if let stock { GlassTabBar.sync(stock) }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            if let stock = self?.stock { GlassTabBar.sync(stock) }
        }
    }
}

enum GlassTabSource: Equatable {
    case stock(UIView)
    case custom(CustomTab)
}

@available(iOS 26.0, *)
enum GlassTabBar {
    static let meter = PerfMeter("Glass][TabBar")
    static weak var stock: UIView?
    static weak var activeSystemBar: GlassSystemTabBar?
    static private(set) var cachedExpandedPlatterWinRect: CGRect?
    // The last stock ordinal known to be the container's actual selection,
    // recorded whenever a selection is resolved exactly (a container
    // read-back in displayIndex, or a stock selection selectStockTab drove
    // successfully). The glass bar's display falls back to it when the
    // container cannot be read back exactly at sync time; the items' active
    // appearance is not usable as the display source (see displayIndex).
    private static var lastStockOrdinal: Int?
    private static var displayLogOrdinal: Int?
    private static var barKey: UInt8 = 0
    private static var iconCache: [IconKey: UIImage] = [:]
    private static var liveMisses: [IconKey: Int] = [:]
    private static weak var row: UIStackView?
    private static weak var platterView: UIView?
    private static var retries = 0
    private static var waitRetries = 0
    private static var waitScheduled = false
    private static var revealedWhileInactive = false
    private static var launchTabApplied = false
    private static var isSyncing = false
    // True while this code assigns the glass bar's selectedItem / items
    // for display purposes; didSelect ignores calls made under it.
    static private(set) var isApplyingProgrammaticSelection = false
    private static var lastSelectOrdinal: Int?
    private static var lastSelectTime: CFTimeInterval = 0

    static func applyProgrammaticSelection(_ bar: GlassSystemTabBar, _ item: UITabBarItem?) {
        isApplyingProgrammaticSelection = true
        defer { isApplyingProgrammaticSelection = false }
        bar.selectedItem = item
    }

    static func applyProgrammaticItems(_ bar: GlassSystemTabBar, _ items: [UITabBarItem]) {
        isApplyingProgrammaticSelection = true
        defer { isApplyingProgrammaticSelection = false }
        bar.setItems(items, animated: false)
    }
    private static var fallbackToStock = false
    private static var earlyHooksInstalled = false
    private static var filmKey: UInt8 = 0
    private static var origEffectKey: UInt8 = 0
    private static var appliedClearEffectKey: UInt8 = 0
    private static var origAlphaKey: UInt8 = 0
    private static var origLayerHiddenKey: UInt8 = 0
    private static var origEdgeHiddenKey: UInt8 = 0
    private static var appliedEdgeStateKey: UInt8 = 0
    private static var bannerPillKey: UInt8 = 0
    private static var bannerBackdropKey: UInt8 = 0
    private static var bannerInterceptedKey: UInt8 = 0
    private static weak var activeStatusBannerView: UIView?
    private static var isExtendingBannerContent = false
    private static var extendedBannerConstraints: [(constraint: NSLayoutConstraint, baseConstant: CGFloat, restoresOnClose: Bool)] = []
    private static var extendedBannerClipViews: [(view: UIView, origClips: Bool)] = []
    private static weak var extendedBannerFrameView: UIView?
    private static var isApplyingGlassStyle = false
    private static var hasAppliedClearStyle = false
    private static var clearStyleLogged = false
    private static var lastSyncedClearWindowState: Bool?
    private static var modifiedEdgeScrollViews = NSHashTable<UIScrollView>.weakObjects()
    private static weak var cachedFallbackTabBar: UITabBar?
    private static var lastFallbackTabBarScan: CFTimeInterval = 0
    private static var tabLabelCache = NSMapTable<UIView, UILabel>.weakToWeakObjects()
    private static var tabIconCache = NSMapTable<UIView, UIView>.weakToWeakObjects()
    static var needsScrollViewBottomEdgeSync: Bool {
        options.useClearGlass || modifiedEdgeScrollViews.count > 0 || lastSyncedClearWindowState == true
    }
    private static var platterLogged = false
    private static var cachedFullBarHeight: CGFloat?
    private static var lastAppliedExtraHeight: CGFloat = 0
    private static let tintObserver = NotificationCenter.default.addObserver(
        forName: .eeveeAlbumColorChanged, object: nil, queue: .main
    ) { _ in
        if let stock, let bar = objc_getAssociatedObject(stock, &barKey) as? GlassSystemTabBar { applyTint(bar) }
        GlassDockCollapse.refreshTint()
    }
    private static let appearanceObserver = NotificationCenter.default.addObserver(
        forName: .eeveeAppearanceChanged, object: nil, queue: .main
    ) { _ in
        if let stock, let bar = objc_getAssociatedObject(stock, &barKey) as? GlassSystemTabBar {
            applyBarAppearance(bar)
            applyGlassStyle(bar)
            applyTint(bar)
            styleBottomStatusBanner(for: stock)
        }
        if let banner = activeStatusBannerView, banner.window != nil {
            styleStatusBannerBar(banner)
        }
        GlassNowPlayingBar.restyleForDockTransition()
        GlassDockCollapse.refreshTint()
    }
    private static var options = UserDefaults.tabBarOptions
    private static var appliedOptions: TabBarOptions?
    private static let observer = NotificationCenter.default.addObserver(
        forName: .eeveeTabBarOptionsChanged, object: nil, queue: .main
    ) { _ in
        options = UserDefaults.tabBarOptions
        // Launch skips the hook when no custom tab is saved yet, so the first add has to arm it before the bar syncs.
        activateGlassCustomTabs()
        if GlassDockCollapse.isCollapsed {
            GlassDockCollapse.setCollapsed(false, animated: false)
        }
        platterView = nil
        cachedExpandedPlatterWinRect = nil
        if let stock {
            sync(stock)
            if let bar = objc_getAssociatedObject(stock, &barKey) as? GlassSystemTabBar {
                applyGlassStyle(bar)
            }
            applyBottomBackstopVisibility(for: stock)
            styleBottomStatusBanner(for: stock)
            if let window = stock.window {
                lastSyncedClearWindowState = nil
                syncAllScrollViewBottomEdges(in: window)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                platterView = nil
                cachedExpandedPlatterWinRect = nil
                GlassNowPlayingBar.restyleForDockTransition()
                if let win = stock.window {
                    GlassDockCollapse.updateOverlayLayout(in: win)
                }
            }
        }
        GlassNowPlayingBar.restyleForDockTransition()
        GlassDockCollapse.refreshTint()
    }
    // A cold launch can lay the stock bar out before its tabs exist, and sometimes nothing lays it out
    // again until the app is backgrounded and reopened. Becoming active is what used to rescue the bar,
    // so sync here as well and rebuild once if the first reveal happened before the scene was active.
    private static let activationObserver = NotificationCenter.default.addObserver(
        forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main
    ) { _ in
        guard let stock else { return }
        waitRetries = 0
        waitScheduled = false
        if revealedWhileInactive,
           let bar = objc_getAssociatedObject(stock, &barKey) as? GlassSystemTabBar,
           (bar.hasRevealed || bar.isPrewarmed), !GlassDockCollapse.isCollapsed {
            revealedWhileInactive = false
            if needsPlatterRebuild(bar) {
                UIView.performWithoutAnimation {
                    rebuild(bar)
                    applyBarAppearance(bar)
                    applyGlassStyle(bar)
                    applyTint(bar)
                }
                eeveeLog("[EeveeSpotify][Glass] Tab bar rebuilt after activation")
            }
        }
        sync(stock)
    }

    struct CachedTabEntry: Equatable {
        let key: String
        let title: String
        let displayTitle: String
        let customTab: CustomTab?
    }

    static func retryDelay(attempt: Int) -> TimeInterval {
        if attempt <= 10 { return 0.03 }
        if attempt <= 20 { return 0.08 }
        return 0.20
    }

    static func buildPrewarmEntries(
        knownTabs: [String],
        options: TabBarOptions,
        customAvailable: Bool
    ) -> [CachedTabEntry] {
        guard !knownTabs.isEmpty else { return [] }
        let stockEntries = knownTabs.map {
            CachedTabEntry(key: $0, title: $0, displayTitle: $0, customTab: nil)
        }
        let customEntries = (customAvailable ? options.customTabs : []).map {
            CachedTabEntry(key: $0.key, title: $0.title, displayTitle: $0.displayTitle, customTab: $0)
        }
        return options.arrange(stockEntries + customEntries, title: \.key)
    }

    static func installEarlyLaunchHooks() {
        guard !earlyHooksInstalled else { return }
        earlyHooksInstalled = true
        EeveeInstallTabBarLaunchHooks(
            { stock in
                guard stock.window != nil else { return }
                prepareStockOnWindow(stock)
            },
            { stock, subview in
                handleStockDidAddSubview(stock, subview: subview)
            },
            { compactView in
                handleCompactViewDidLayout(compactView)
            }
        )
        EeveeInstallStatusBannerHook { banner in
            styleStatusBannerBar(banner)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak banner] in
                if let banner, banner.window != nil {
                    styleStatusBannerBar(banner)
                }
            }
        }
    }

    private static func isManagedOverlaySubview(_ view: UIView) -> Bool {
        view is GlassSystemTabBar || view is GlassCollapsedDockOverlayView
    }

    private static func suppressStockChrome(in stock: UIView, bar: GlassSystemTabBar?) {
        guard !fallbackToStock else { return }
        UIView.performWithoutAnimation {
            if stock.backgroundColor != .clear {
                stock.backgroundColor = .clear
            }
            if stock.layer.backgroundColor != nil {
                stock.layer.backgroundColor = nil
            }
            for sub in stock.subviews where sub !== bar && !isManagedOverlaySubview(sub) {
                if sub.alpha != 0 { sub.alpha = 0 }
                if sub.isUserInteractionEnabled { sub.isUserInteractionEnabled = false }
            }
        }
        applyBottomBackstopVisibility(for: stock)
        if let window = stock.window, options.useClearGlass, lastSyncedClearWindowState != true {
            lastSyncedClearWindowState = true
            syncAllScrollViewBottomEdges(in: window)
        }
    }

    private static func restoreStockChromeOnFallback(in stock: UIView, bar: GlassSystemTabBar) {
        guard !fallbackToStock else { return }
        fallbackToStock = true
        EeveeSetLiquidGlassTabBarActive(false)
        UIView.performWithoutAnimation {
            bar.isHidden = true
            bar.alpha = 0
            for sub in stock.subviews where sub !== bar && !isManagedOverlaySubview(sub) {
                sub.alpha = 1
                sub.isUserInteractionEnabled = true
            }
        }
        eeveeLog("[EeveeSpotify][Glass] Tab bar fell back to stock after %d wait retries", waitRetries)
    }

    private static func handleStockDidAddSubview(_ stock: UIView, subview: UIView) {
        guard !fallbackToStock, !isManagedOverlaySubview(subview) else { return }
        UIView.performWithoutAnimation {
            if subview.alpha != 0 { subview.alpha = 0 }
            if subview.isUserInteractionEnabled { subview.isUserInteractionEnabled = false }
        }
    }

    private static func prepareStockOnWindow(_ stock: UIView) {
        _ = observer
        _ = tintObserver
        _ = appearanceObserver
        _ = activationObserver
        activateGlassCustomTabs()
        self.stock = stock
        let bar = systemBar(on: stock)
        suppressStockChrome(in: stock, bar: bar)
        if !bar.hasRevealed && !bar.isPrewarmed {
            prewarmIfPossible(bar, over: stock)
        }
        if !isSyncing {
            sync(stock)
        }
    }

    private static func handleCompactViewDidLayout(_ compactView: UIView) {
        guard !isSyncing else { return }
        var cur = compactView.superview
        var depth = 0
        while let parent = cur, depth < 4 {
            if NSStringFromClass(type(of: parent)) == GlassTabBarViewHook.targetName {
                if let bar = objc_getAssociatedObject(parent, &barKey) as? GlassSystemTabBar {
                    if !bar.hasRevealed || bar.isPrewarmed {
                        sync(parent)
                    }
                } else {
                    sync(parent)
                }
                return
            }
            cur = parent.superview
            depth += 1
        }
    }

    private static func prewarmIfPossible(_ bar: GlassSystemTabBar, over stock: UIView) {
        guard !bar.hasRevealed, !bar.isPrewarmed, !fallbackToStock else { return }
        guard stock.bounds.width >= 100, stock.bounds.height >= 30 else { return }
        activateGlassCustomTabs()
        let entries = buildPrewarmEntries(
            knownTabs: UserDefaults.knownTabs,
            options: options,
            customAvailable: CustomTabs.available
        )
        guard !entries.isEmpty else { return }

        let layout = barFrameLayout(in: stock)
        let entryTitles = entries.map { $0.displayTitle }
        let effectiveHideLabels = options.hideLabels || shouldAutoHideLabels(barWidth: layout.frame.width, titles: entryTitles)
        var resolvedItems: [UITabBarItem] = []
        resolvedItems.reserveCapacity(entries.count)
        for (idx, entry) in entries.enumerated() {
            let normal: UIImage?
            let filled: UIImage?
            if let tab = entry.customTab {
                normal = tab.outlineImage
                filled = tab.image
            } else {
                normal = TabIconStore.load(entry.title)
                filled = TabIconStore.load("\(entry.title)-active")
            }
            guard let img = normal ?? filled else { return }
            let selImg = filled ?? img
            let fullTitle = entry.displayTitle
            let shownTitle = effectiveHideLabels ? nil : fullTitle
            let item = UITabBarItem(title: shownTitle, image: img, tag: idx)
            item.selectedImage = selImg
            item.accessibilityLabel = fullTitle
            resolvedItems.append(item)
        }

        let initialIndex = options.launchTab.flatMap { wanted in
            entries.firstIndex { $0.customTab == nil && $0.title == wanted }
        } ?? 0

        UIView.performWithoutAnimation {
            suppressStockChrome(in: stock, bar: bar)
            bar.effectiveHideLabels = effectiveHideLabels
            bar.bottomSink = layout.bottomSink
            if bar.frame != layout.frame {
                bar.frame = layout.frame
            }
            applyBarAppearance(bar)
            bar.isHidden = GlassDockCollapse.isCollapsed
            bar.alpha = GlassDockCollapse.isCollapsed ? 0 : 1
            applyProgrammaticItems(bar, resolvedItems)
            bar.appliedSourceKeys = entries.map(\.key)
            if initialIndex < resolvedItems.count {
                applyProgrammaticSelection(bar, resolvedItems[initialIndex])
            }
            bar.setNeedsLayout()
            bar.layoutIfNeeded()
            applyGlassStyle(bar)
            applyTint(bar)
            if stock.subviews.last !== bar { stock.bringSubviewToFront(bar) }
        }
        bar.isPrewarmed = true
        bar.prewarmedKeys = entries.map(\.key)
        appliedOptions = options
        if stock.window?.windowScene?.activationState != .foregroundActive {
            revealedWhileInactive = true
        }
        if let window = stock.window {
            _ = currentPlatterRect(in: window)
            GlassDockCollapse.updateOverlayLayout(in: window)
            GlassNowPlayingBar.restyleIfNeeded()
        }
        eeveeLog("[EeveeSpotify][Glass] Tab bar prewarmed with %d cached items", resolvedItems.count)
    }

    private static func needsPlatterRebuild(_ bar: GlassSystemTabBar) -> Bool {
        platterView = nil
        guard let p = platter(in: bar) else { return true }
        return p.isHidden || p.alpha < 0.05 || p.bounds.width < 100 || p.bounds.height < 30
    }

    static func sync(_ stock: UIView) {
        guard !isSyncing else { return }
        isSyncing = true
        defer { isSyncing = false }

        _ = observer
        _ = tintObserver
        _ = appearanceObserver
        _ = activationObserver
        activateGlassCustomTabs()
        self.stock = stock
        let bar = systemBar(on: stock)
        suppressStockChrome(in: stock, bar: bar)

        guard let row = tabRow(in: stock) else {
            prewarmIfPossible(bar, over: stock)
            waitForTabs(stock)
            return
        }
        if !bar.hasRevealed || row.bounds.height <= 0 || row.arrangedSubviews.allSatisfy({ $0.bounds.width < 20 }) {
            row.superview?.setNeedsLayout()
            row.superview?.layoutIfNeeded()
            row.layoutIfNeeded()
        }

        let visibleArranged = row.arrangedSubviews.filter { !$0.isHidden }
        let sizedTabs = visibleArranged.filter { $0.bounds.width >= 20 }
        let tabs: [UIView]
        if !sizedTabs.isEmpty {
            tabs = sizedTabs
        } else if visibleArranged.count >= 3 && visibleArranged.allSatisfy({ !(label(in: $0)?.text ?? "").isEmpty }) {
            tabs = visibleArranged
        } else {
            tabs = []
        }
        guard !tabs.isEmpty else {
            prewarmIfPossible(bar, over: stock)
            waitForTabs(stock)
            return
        }
        waitRetries = 0
        if fallbackToStock {
            fallbackToStock = false
            EeveeSetLiquidGlassTabBarActive(true)
            suppressStockChrome(in: stock, bar: bar)
        }

        let labels = Dictionary(tabs.map { (ObjectIdentifier($0), label(in: $0)) }) { first, _ in first }
        func labelOf(_ tab: UIView) -> UILabel? { labels[ObjectIdentifier(tab)] ?? nil }
        func title(_ tab: UIView) -> String? { labelOf(tab)?.text }

        rememberTitles(tabs.compactMap(title), of: tabs.count)
        func key(_ source: GlassTabSource) -> String? {
            switch source {
            case .stock(let tab): return title(tab)
            case .custom(let tab): return tab.key
            }
        }
        func name(_ source: GlassTabSource) -> String? {
            switch source {
            case .stock(let tab): return title(tab)
            case .custom(let tab): return tab.displayTitle
            }
        }
        let customTabs = CustomTabs.available ? options.customTabs : []
        let sources = options.arrange(tabs.map(GlassTabSource.stock) + customTabs.map(GlassTabSource.custom), title: key)
        let sourceKeys = sources.map { key($0) ?? "" }

        let layout = barFrameLayout(in: stock)
        let frame = layout.frame
        var geometryChanged = false
        if GlassDockCollapse.isCollapsed {
            if bar.alpha != 0 { bar.alpha = 0 }
            if !bar.isHidden { bar.isHidden = true }
            if bar.isUserInteractionEnabled { bar.isUserInteractionEnabled = false }
        } else {
            if bar.bottomSink != layout.bottomSink {
                bar.bottomSink = layout.bottomSink
            }
            if bar.frame != frame, frame.width >= 100, frame.height >= 30 {
                UIView.performWithoutAnimation {
                    bar.frame = frame
                    bar.setNeedsLayout()
                    bar.layoutIfNeeded()
                }
                geometryChanged = true
            }
        }

        let activeFlags = sources.map { source -> Bool in
            guard case .stock(let tab) = source else { return false }
            return isActive(tab, label: labelOf(tab))
        }

        let sourceTitles = sources.map { name($0) ?? "" }
        let effectiveHideLabels = options.hideLabels
            || shouldAutoHideLabels(barWidth: frame.width, titles: sourceTitles)

        let seamlessAdopt = bar.isPrewarmed
            && !bar.hasRevealed
            && appliedOptions == options
            && bar.effectiveHideLabels == effectiveHideLabels
            && bar.prewarmedKeys == sourceKeys
            && (bar.items?.count == sources.count)

        if seamlessAdopt {
            bar.sources = sources
            bar.appliedSourceKeys = sourceKeys
        } else if sources != bar.sources || appliedOptions != options || bar.effectiveHideLabels != effectiveHideLabels {
            // Same tabs, merely recreated stock views: adopt the new views
            // but keep the existing items. Rebuilding items on every such
            // sync resets selectedItem and feeds the layout/selection
            // feedback loop; it also used to force-expand a collapsed dock.
            // A label-visibility change still rebuilds, as upstream does.
            let keysUnchanged = appliedOptions == options
                && bar.effectiveHideLabels == effectiveHideLabels
                && bar.appliedSourceKeys == sourceKeys
                && !sourceKeys.contains("")
                && bar.items?.count == sources.count
            if keysUnchanged {
                bar.sources = sources
            } else {
                if GlassDockCollapse.isCollapsed {
                    GlassDockCollapse.setCollapsed(false, animated: false)
                }
                bar.sources = sources
                bar.effectiveHideLabels = effectiveHideLabels
                appliedOptions = options
                platterView = nil
                cachedExpandedPlatterWinRect = nil
                let newItems: [UITabBarItem] = zip(sources, activeFlags).enumerated().map { idx, pair in
                    let (entry, active) = pair
                    let fullTitle = name(entry)
                    let item = UITabBarItem(title: effectiveHideLabels ? nil : fullTitle, image: nil, tag: idx)
                    item.accessibilityLabel = fullTitle
                    switch entry {
                    case .custom(let tab):
                        item.image = tab.outlineImage
                        item.selectedImage = tab.image
                    case .stock(let source):
                        if isActionItem(source), createItemIsOpen(source),
                           let open = createOpenImage(source) ?? createCloseGlyph {
                            item.image = open
                            item.selectedImage = open
                        } else {
                            let stockTitle = title(source)
                            let normal = glyph(of: source, title: stockTitle, active: false, isActive: active)
                            let filled = glyph(of: source, title: stockTitle, active: true, isActive: active)
                            item.image = normal ?? filled
                            item.selectedImage = filled ?? normal
                        }
                    }
                    return item
                }
                UIView.performWithoutAnimation {
                    applyProgrammaticItems(bar, newItems)
                    bar.appliedSourceKeys = sourceKeys
                    bar.setNeedsLayout()
                    bar.layoutIfNeeded()
                }
            }
        }

        var missing = false
        let items = bar.items ?? []
        for ((item, entry), active) in zip(zip(items, sources), activeFlags) {
            let fullTitle = name(entry)
            let shownTitle = effectiveHideLabels ? nil : fullTitle
            if shownTitle != item.title { item.title = shownTitle }
            if item.accessibilityLabel != fullTitle { item.accessibilityLabel = fullTitle }
            switch entry {
            case .custom(let tab):
                if item.image == nil {
                    item.image = tab.outlineImage
                    item.selectedImage = tab.image
                }
            case .stock(let source):
                if isActionItem(source), createItemIsOpen(source),
                   let open = createOpenImage(source) ?? createCloseGlyph {
                    // While the create menu is open the stock button
                    // becomes a close (✕) button; show that state here
                    // instead of leaving the + selected — Spotify's own
                    // current rendering of the item where it can be
                    // captured (see createOpenImage), a plain ✕ glyph in
                    // this bar's style as fallback. (The stock morph
                    // animation itself is Spotify's and is not replayed.)
                    if item.image !== open { item.image = open }
                    if item.selectedImage !== open { item.selectedImage = open }
                } else {
                    let stockTitle = title(source)
                    let normal = glyph(of: source, title: stockTitle, active: false, isActive: active)
                    let filled = glyph(of: source, title: stockTitle, active: true, isActive: active)
                    if let image = normal ?? filled, item.image !== image { item.image = image }
                    if let image = filled ?? normal, item.selectedImage !== image { item.selectedImage = image }
                }
            }
            missing = missing || item.image == nil
        }
        let custom = CustomTabs.selectedKey.flatMap { key in sources.firstIndex { if case .custom(let tab) = $0 { return tab.key == key } else { return false } } }
        let active = custom ?? displayIndex(sources: sources, tabs: tabs, stock: stock, activeFlags: activeFlags, pendingIndex: bar.pendingDisplayIndex)
        if let active, active < items.count, bar.selectedItem !== items[active] {
            applyProgrammaticSelection(bar, items[active])
            if custom == nil, active != activeFlags.firstIndex(of: true), displayLogOrdinal != active {
                displayLogOrdinal = active
                eeveeLog(
                    "[EeveeSpotify][Glass] Tab display follows the actual selection: index %d (appearance index %@)",
                    active, activeFlags.firstIndex(of: true).map { String($0) } ?? "-"
                )
            }
        }
        if missing {
            if !bar.hasRevealed && !bar.isPrewarmed {
                prewarmIfPossible(bar, over: stock)
            }
            if retries < 40 {
                retries += 1
                let delay = retryDelay(attempt: retries)
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak stock] in
                    guard let stock else { return }
                    sync(stock)
                }
            }
        }

        applyBarAppearance(bar)
        applyBottomBackstopVisibility(for: stock)
        styleBottomStatusBanner(for: stock)
        reveal(bar, over: stock, ready: !missing || retries >= 40, seamlessAdopt: seamlessAdopt)
        applyLaunchTab(tabs, title: title, label: labelOf)
        applyGlassStyle(bar)
        applyTint(bar)

        if abs(layout.extraTopHeight - lastAppliedExtraHeight) > 0.5 {
            lastAppliedExtraHeight = layout.extraTopHeight
            geometryChanged = true
        }
        if stock.subviews.last !== bar { stock.bringSubviewToFront(bar) }
        GlassDockCollapse.ensureOverlayOnTop(in: stock)

        if let window = stock.window {
            let clear = options.useClearGlass
            if lastSyncedClearWindowState != clear {
                lastSyncedClearWindowState = clear
                syncAllScrollViewBottomEdges(in: window)
            }
            let prev = cachedExpandedPlatterWinRect
            let current = currentPlatterRect(in: window)
            GlassDockCollapse.updateOverlayLayout(in: window)
            if geometryChanged || current != prev {
                GlassNowPlayingBar.restyleForDockTransition()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak stock] in
                    guard let stock, let win = stock.window else { return }
                    _ = currentPlatterRect(in: win)
                    styleBottomStatusBanner(for: stock)
                    GlassNowPlayingBar.restyleForDockTransition()
                    GlassDockCollapse.updateOverlayLayout(in: win)
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.28) { [weak stock] in
                    guard let stock, let win = stock.window else { return }
                    _ = currentPlatterRect(in: win)
                    styleBottomStatusBanner(for: stock)
                    GlassNowPlayingBar.restyleIfNeeded()
                    GlassDockCollapse.updateOverlayLayout(in: win)
                }
            }
        }
    }

    static func currentPlatterRect(in window: UIWindow) -> CGRect? {
        if GlassDockCollapse.isCollapsed,
           let cached = cachedExpandedPlatterWinRect,
           cached.width >= 100,
           abs(cached.minX * 2 + cached.width - window.bounds.width) < 120 {
            return cached
        }

        if let bar = activeSystemBar, bar.window === window, (bar.hasRevealed || bar.isPrewarmed), !bar.isHidden, bar.alpha > 0.05,
           let platter = platter(in: bar) {
            let rect = platter.convert(platter.bounds, to: window)
            if rect.width >= 100, rect.height >= 36 {
                let isHorizontallyCentered = rect.minX >= 0 && rect.maxX <= window.bounds.width &&
                    abs(rect.midX - window.bounds.midX) <= 60
                if !GlassDockCollapse.isCollapsed && isHorizontallyCentered {
                    cachedExpandedPlatterWinRect = rect
                }
                return rect
            }
        }

        if let nativePlatter = findNativePlatter(in: window) {
            let rect = nativePlatter.convert(nativePlatter.bounds, to: window)
            if rect.width >= 100, rect.height >= 36 {
                let isHorizontallyCentered = rect.minX >= 0 && rect.maxX <= window.bounds.width &&
                    abs(rect.midX - window.bounds.midX) <= 60
                if !GlassDockCollapse.isCollapsed && isHorizontallyCentered {
                    cachedExpandedPlatterWinRect = rect
                }
                return rect
            }
        }

        if let cached = cachedExpandedPlatterWinRect,
           cached.width >= 100,
           abs(cached.minX * 2 + cached.width - window.bounds.width) < 120 {
            return cached
        }
        return nil
    }

    static func isTabBarVisibleOnScreen(in window: UIWindow) -> Bool {
        activeNativeTabBar(in: window) != nil
    }

    static func activeNativeTabBar(in window: UIWindow) -> UITabBar? {
        if let bar = activeSystemBar, bar.window === window,
           (bar.hasRevealed || bar.isPrewarmed), (!bar.isHidden || GlassDockCollapse.isCollapsed) {
            if let stock = bar.superview {
                if stock.isHidden || stock.alpha < 0.05 { return nil }
                let stockWin = stock.convert(stock.bounds, to: window)
                if stockWin.minY >= window.bounds.height - 12 || stockWin.maxY < window.bounds.height * 0.55 {
                    return nil
                }
            }
            return bar
        }
        if let cached = cachedFallbackTabBar, cached.window === window,
           (!cached.isHidden || GlassDockCollapse.isCollapsed),
           cached.bounds.width >= 120, cached.bounds.height >= 36 {
            let rect = cached.convert(cached.bounds, to: window)
            if rect.midY >= window.bounds.height * 0.55 && rect.minY < window.bounds.height - 12 {
                return cached
            }
        }
        let now = CACurrentMediaTime()
        guard now - lastFallbackTabBarScan >= 0.35 else { return nil }
        lastFallbackTabBarScan = now
        let found = window.eeveeFirst(UITabBar.self) { bar in
            guard (!bar.isHidden || GlassDockCollapse.isCollapsed), bar.bounds.width >= 120, bar.bounds.height >= 36 else { return false }
            let rect = bar.convert(bar.bounds, to: window)
            return rect.midY >= window.bounds.height * 0.55 && rect.minY < window.bounds.height - 12
        }
        cachedFallbackTabBar = found
        return found
    }

    static func triggerTab(search: Bool) {
        if let bar = activeSystemBar, !bar.sources.isEmpty {
            let items = bar.items ?? []
            let titles: [String] = bar.sources.enumerated().map { idx, source in
                if idx < items.count, let itemTitle = items[idx].title, !itemTitle.isEmpty {
                    return itemTitle.lowercased()
                }
                switch source {
                case .stock(let tab): return (label(in: tab)?.text ?? "").lowercased()
                case .custom(let tab): return tab.displayTitle.lowercased()
                }
            }
            let selectedIndex = bar.selectedItem.flatMap { bar.items?.firstIndex(of: $0) }
            let targetIndex: Int?
            if search {
                let keywords = ["search", "搜索", "搜尋", "検索", "buscar", "rechercher", "suche", "cerca", "поиск", "검색", "find"]
                targetIndex = titles.firstIndex { t in keywords.contains { t.contains($0) } }
                    ?? (bar.sources.count > 1 ? 1 : bar.sources.indices.first)
            } else {
                let keywords = ["home", "主页", "主頁", "首頁", "ホーム", "inicio", "accueil", "start", "главная", "홈"]
                targetIndex = titles.firstIndex { t in keywords.contains { t.contains($0) } }
                    ?? bar.sources.indices.first
            }
            if let idx = targetIndex, idx < bar.sources.count {
                // If user taps the left Home button while already on Home, just expand the dock without re-firing Home tap.
                if !search && selectedIndex == idx { return }
                if let items = bar.items, idx < items.count {
                    applyProgrammaticSelection(bar, items[idx])
                    bar.tabBar(bar, didSelect: items[idx])
                } else if case .stock(let source) = bar.sources[idx] {
                    CustomTabs.deselect()
                    let stockViews = bar.sources.compactMap { entry -> UIView? in
                        if case .stock(let view) = entry { return view } else { return nil }
                    }
                    _ = selectStockTab(source, among: stockViews)
                }
            }
            return
        }

        // Fallback for native UITabBarController (when custom GlassTabBar is disabled)
        guard let window = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene }).flatMap(\.windows).first(where: \.isKeyWindow),
              let tabBar = activeNativeTabBar(in: window),
              let tbc = tabBarController(for: tabBar),
              let vcs = tbc.viewControllers, !vcs.isEmpty else { return }

        var targetIdx = 0
        if search {
            let items = tabBar.items ?? []
            let keywords = ["search", "搜索", "搜尋", "検索", "buscar", "rechercher", "suche", "cerca", "поиск", "검색", "find"]
            if let found = items.firstIndex(where: { item in
                let t = (item.title ?? "").lowercased()
                return keywords.contains { t.contains($0) }
            }) {
                targetIdx = min(found, vcs.count - 1)
            } else {
                targetIdx = min(1, vcs.count - 1)
            }
        }
        if tbc.selectedIndex != targetIdx {
            tbc.selectedIndex = targetIdx
            tbc.delegate?.tabBarController?(tbc, didSelect: vcs[targetIdx])
        }
    }

    private static func tabBarController(for tabBar: UITabBar) -> UITabBarController? {
        if let tbc = tabBar.delegate as? UITabBarController { return tbc }
        var resp: UIResponder? = tabBar.next
        while let current = resp {
            if let tbc = current as? UITabBarController { return tbc }
            resp = current.next
        }
        return nil
    }

    private static func findNativePlatter(in window: UIWindow) -> UIView? {
        var found: UIView?
        var queue: [UIView] = [window]
        var index = 0
        while index < queue.count {
            let v = queue[index]
            index += 1
            if let tabBar = v as? UITabBar, !tabBar.isHidden, tabBar.alpha > 0.05 {
                let rect = tabBar.convert(tabBar.bounds, to: window)
                if rect.midY >= window.bounds.height * 0.55, let p = platter(in: tabBar) {
                    found = p
                    break
                }
            }
            queue += v.subviews
        }
        return found
    }

    // Which item the glass bar shows as selected, as an index into sources.
    // The stock items' active appearance is NOT the source: in the SwiftUI
    // Element realization it does not track programmatic selection (it stays
    // on the launch tab after the container's selection has moved — the same
    // staleness round 5 removed from the tap mapping), so deriving the
    // display from it snapped the bar's selection back to the launch tab
    // after every successful tab switch: the page moved, the bar's selected
    // item did not. The display instead follows the selection itself:
    // - the create item, while the create menu is open (the menu's state
    //   manager is what marks the stock item open; the page selection does
    //   not move while the menu is up);
    // - the tab container's selected view controller, inverted through the
    //   identified action items — exact whenever the identified count
    //   reconciles with the controller count, which is the configuration
    //   every observed session runs. GlassTabBarContainerHook re-runs sync
    //   after every selection change through the container's setter, and
    //   the stock bar's layout hook re-runs it on layout, so this read-back
    //   tracks selections however they were made (glass taps, deep links,
    //   Spotify's own programmatic selection);
    // - the last exactly-known selection (a read-back above, or a stock
    //   selection selectStockTab drove successfully), for the syncs where
    //   the container cannot be read back exactly;
    // - the items' appearance, only before any of the above has ever
    //   resolved — at cold start the appearance still shows the launch tab,
    //   which is the actual selection at that point.
    private static func displayIndex(sources: [GlassTabSource], tabs: [UIView], stock: UIView, activeFlags: [Bool], pendingIndex: Int? = nil) -> Int? {
        let actions = actionOrdinals(in: tabs)
        func sourcesIndex(ofOrdinal ordinal: Int) -> Int? {
            guard ordinal >= 0, ordinal < tabs.count else { return nil }
            let view = tabs[ordinal]
            return sources.firstIndex { entry in
                if case .stock(let candidate) = entry { return candidate === view }
                return false
            }
        }
        if let ordinal = openCreateMenuOrdinal(in: tabs), let index = sourcesIndex(ofOrdinal: ordinal) {
            return index
        }
        // A create-menu tap's reserved selection (see
        // pendingDisplayIndex): the menu has closed but the
        // container has not moved yet, so reading it here would
        // flash the indicator to the pre-menu tab first.
        if let pendingIndex, pendingIndex < sources.count {
            return pendingIndex
        }
        if let ordinal = containerSelectedOrdinal(from: stock, stockCount: tabs.count, actionOrdinals: actions) {
            lastStockOrdinal = ordinal
            if let index = sourcesIndex(ofOrdinal: ordinal) { return index }
        }
        if let ordinal = lastStockOrdinal, let index = sourcesIndex(ofOrdinal: ordinal) {
            return index
        }
        return activeFlags.firstIndex(of: true)
    }

    // The stock ordinal of the tab container's currently selected view
    // controller, or nil when it cannot be determined exactly. The walk and
    // the KVC reads mirror selectStockTab's container lookup. The inversion
    // (controller position -> stock ordinal) is exact only when the
    // identified action items account for the whole gap between the stock
    // count and the controller count; if the counts do not reconcile, the
    // identified set is incomplete (or over-complete) and an inverted
    // ordinal could be off by the unidentified gaps, so the read is
    // distrusted rather than approximated.
    private static func containerSelectedOrdinal(from stock: UIView, stockCount: Int, actionOrdinals: Set<Int>) -> Int? {
        var responder: UIResponder? = stock
        while let current = responder {
            if let container = current as? UIViewController,
               container.responds(to: NSSelectorFromString("setSelectedViewController:")),
               let controllers = tabControllers(of: container),
               container.responds(to: NSSelectorFromString("selectedViewController")),
               let selected = container.value(forKey: "selectedViewController") as? UIViewController,
               let position = controllers.firstIndex(of: selected) {
                guard stockCount - actionOrdinals.count == controllers.count else { return nil }
                var rank = -1
                for ordinal in 0..<stockCount where !actionOrdinals.contains(ordinal) {
                    rank += 1
                    if rank == position { return ordinal }
                }
                return nil
            }
            responder = current.next
        }
        return nil
    }

    // The create item's stock ordinal while the create menu is open, else
    // nil. The item itself is found by the create-specific signals,
    // independent of the full action-item identification.
    private static func openCreateMenuOrdinal(in stockViews: [UIView]) -> Int? {
        for (ordinal, view) in stockViews.enumerated() {
            let hasCreateItemView = view.eeveeFirst(UIView.self) {
                NSStringFromClass(type(of: $0)).hasSuffix("CreateMenuTabBarItemView")
            } != nil
            let isCreateItem: Bool
            if hasCreateItemView {
                isCreateItem = true
            } else if let identity = itemIdentity(view), UserDefaults.knownCreateTabIdentities.contains(identity) {
                isCreateItem = true
            } else {
                isCreateItem = false
            }
            guard isCreateItem else { continue }
            // The menu's open state, read from the item itself: the item
            // view keeps its own isCurrentlyOpen — the very flag Spotify's
            // rendering of this item follows — updated by the selection
            // controller as the menu opens and closes.
            if createItemIsOpen(view) { return ordinal }
            return nil
        }
        return nil
    }

    private static let createCloseGlyph = UIImage(
        systemName: "xmark",
        withConfiguration: UIImage.SymbolConfiguration(pointSize: 19, weight: .bold))

    // The stock create item's appearance while its menu is open —
    // Spotify's own ✕ in its disc — rendered from the item's create
    // view as it currently stands, cropped to the square around the
    // icon that carries the disc, at tab-item size, in full color.
    // Nil when the pieces cannot be found or the render is empty, in
    // which case the caller falls back to a plain ✕ glyph.
    private static func createOpenImage(_ itemView: UIView) -> UIImage? {
        let createView = itemView.eeveeFirst(UIView.self) {
            NSStringFromClass(type(of: $0)).hasSuffix("CreateMenuTabBarItemView")
        }
        guard let createView, let icon = iconView(in: itemView) else { return nil }
        let center = icon.convert(CGPoint(x: icon.bounds.midX, y: icon.bounds.midY), to: createView)
        let side = max(icon.bounds.height * 2.2, 30)
        let crop = CGRect(x: center.x - side / 2, y: center.y - side / 2, width: side, height: side)
        let target: CGFloat = 30
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: target, height: target))
        let image = renderer.image { context in
            let cg = context.cgContext
            cg.scaleBy(x: target / side, y: target / side)
            cg.translateBy(x: -crop.minX, y: -crop.minY)
            createView.layer.render(in: cg)
        }
        return image.withRenderingMode(.alwaysOriginal)
    }

    // Reads the create item view's isCurrentlyOpen ivar (a stored Bool
    // with no ObjC accessor) through the runtime's ivar table. Any
    // missing piece — no such item view, no such ivar on this build —
    // reads as closed, which is the pre-existing behavior.
    private static func createItemIsOpen(_ itemView: UIView) -> Bool {
        let createView = itemView.eeveeFirst(UIView.self) {
            NSStringFromClass(type(of: $0)).hasSuffix("CreateMenuTabBarItemView")
        }
        guard let createView,
              let cls = object_getClass(createView),
              let ivar = class_getInstanceVariable(cls, "isCurrentlyOpen") else { return false }
        let address = Unmanaged.passUnretained(createView).toOpaque().advanced(by: ivar_getOffset(ivar))
        return address.load(as: Bool.self)
    }

    // Stock subviews stay suppressed from frame 0 so launch never flashes the non-glass stock bar.
    private static func reveal(_ bar: GlassSystemTabBar, over stock: UIView, ready: Bool, seamlessAdopt: Bool) {
        guard ready else { return }
        if !bar.hasRevealed {
            let wasPrewarmed = bar.isPrewarmed
            bar.hasRevealed = true
            bar.isPrewarmed = false
            bar.prewarmedKeys = []
            suppressStockChrome(in: stock, bar: bar)

            if seamlessAdopt && wasPrewarmed && !bar.isHidden && bar.alpha > 0.9 {
                applyGlassStyle(bar)
                applyTint(bar)
                eeveeLog("[EeveeSpotify][Glass] Tab bar seamlessly adopted prewarmed items after %d retries", retries)
            } else {
                UIView.performWithoutAnimation {
                    bar.isHidden = GlassDockCollapse.isCollapsed
                    bar.alpha = GlassDockCollapse.isCollapsed ? 0 : 1
                    rebuild(bar)
                    applyBarAppearance(bar)
                    applyGlassStyle(bar)
                    applyTint(bar)
                }
                eeveeLog("[EeveeSpotify][Glass] Tab bar revealed after %d retries", retries)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                applyGlassStyle(bar)
                applyBottomBackstopVisibility(for: stock)
                styleBottomStatusBanner(for: stock)
                GlassNowPlayingBar.restyleIfNeeded()
                if let win = stock.window {
                    syncAllScrollViewBottomEdges(in: win)
                    GlassDockCollapse.updateOverlayLayout(in: win)
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.75) {
                applyGlassStyle(bar)
                applyBottomBackstopVisibility(for: stock)
                styleBottomStatusBanner(for: stock)
                GlassNowPlayingBar.restyleIfNeeded()
                if let win = stock.window {
                    syncAllScrollViewBottomEdges(in: win)
                    GlassDockCollapse.updateOverlayLayout(in: win)
                }
            }
        }
        suppressStockChrome(in: stock, bar: bar)
        // Revealing before the scene is active can leave the glass platter blank until another layout
        // pass, which is why switching apps used to bring the bar back.
        if stock.window?.windowScene?.activationState != .foregroundActive {
            revealedWhileInactive = true
        }
    }

    // Items laid out while hidden (or before the scene is active) keep squashed or blank labels, so
    // they are rebuilt once the bar is on screen.
    private static func rebuild(_ bar: GlassSystemTabBar) {
        let selected = bar.selectedItem.flatMap { bar.items?.firstIndex(of: $0) }
        let fresh = (bar.items ?? []).map { UITabBarItem(title: $0.title, image: $0.image, selectedImage: $0.selectedImage) }
        applyProgrammaticItems(bar, fresh)
        if let selected, selected < fresh.count { applyProgrammaticSelection(bar, fresh[selected]) }
        bar.setNeedsLayout()
        bar.layoutIfNeeded()
    }

    // A cold launch can run layout before Spotify adds or unhides its tab items, and no later layout
    // pass is guaranteed. Poll rapidly while waiting for real stock tabs; fall back to stock if they never appear.
    private static func waitForTabs(_ stock: UIView) {
        guard let bar = objc_getAssociatedObject(stock, &barKey) as? GlassSystemTabBar,
              (bar.isHidden || bar.isPrewarmed), !bar.hasRevealed else { return }
        guard waitRetries < 60 else {
            if !bar.isPrewarmed {
                restoreStockChromeOnFallback(in: stock, bar: bar)
            }
            return
        }
        guard !waitScheduled else { return }
        waitScheduled = true
        waitRetries += 1
        let delay = retryDelay(attempt: waitRetries)
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak stock] in
            waitScheduled = false
            guard let stock else { return }
            sync(stock)
        }
    }

    // Switches the floating UITabBar capsule between standard frosted glass (.regular) and clear glass (.clear),
    // and hides auxiliary blur/backdrop plates when Clear Glass Dock is enabled. Fully reversible when turned off.
    static func applyGlassStyle(_ bar: GlassSystemTabBar) {
        let clear = options.useClearGlass
        if !clear && !hasAppliedClearStyle {
            return
        }
        guard !isApplyingGlassStyle else { return }
        isApplyingGlassStyle = true
        defer { isApplyingGlassStyle = false }

        if clear {
            hasAppliedClearStyle = true
        }
        let platterNode = platter(in: bar)

        var queue: [UIView] = bar.subviews
        var idx = 0
        var diag: [String] = []

        while idx < queue.count {
            let view = queue[idx]
            idx += 1
            if !(view is UILabel), !(view is UIImageView), !(view is UIControl), !view.subviews.isEmpty {
                queue += view.subviews
            }

            let cls = NSStringFromClass(type(of: view))
            if let ev = view as? UIVisualEffectView {
                let effName = ev.effect.map { NSStringFromClass(type(of: $0)) } ?? "nil"
                if clear && !clearStyleLogged {
                    diag.append("\(cls)(\(Int(ev.bounds.width))x\(Int(ev.bounds.height)),eff=\(effName))")
                }

                // Never replace UIGlassContainerEffect containers.
                if ev.effect is UIGlassContainerEffect || effName.contains("Container") {
                    continue
                }

                let isWide = ev.bounds.width >= 140 || (platterNode != nil && ev === platterNode)
                guard isWide else { continue }

                if ev.effect is UIBlurEffect {
                    if clear {
                        if objc_getAssociatedObject(ev, &origAlphaKey) == nil {
                            objc_setAssociatedObject(ev, &origAlphaKey, NSNumber(value: Double(ev.alpha)), .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
                        }
                        if ev.alpha != 0 { ev.alpha = 0 }
                    } else if let saved = objc_getAssociatedObject(ev, &origAlphaKey) as? NSNumber {
                        ev.alpha = CGFloat(saved.doubleValue)
                        objc_setAssociatedObject(ev, &origAlphaKey, nil, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
                    }
                    continue
                }

                let isGlassCandidate = (ev.effect is UIGlassEffect)
                    || effName.contains("Glass")
                    || effName.contains("Platter")
                    || effName.contains("Backdrop")
                    || cls.contains("Platter")
                    || cls.contains("Background")
                    || cls.contains("Backdrop")
                    || cls.contains("Glass")
                guard isGlassCandidate else { continue }

                if clear {
                    if objc_getAssociatedObject(ev, &origEffectKey) == nil {
                        let stored: Any = ev.effect ?? NSNull()
                        objc_setAssociatedObject(ev, &origEffectKey, stored, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
                    }
                    let applied = objc_getAssociatedObject(ev, &appliedClearEffectKey) as? UIVisualEffect
                    if applied == nil || ev.effect !== applied {
                        let clearEffect = UIGlassEffect(style: .clear)
                        if let existingGlass = ev.effect as? UIGlassEffect {
                            clearEffect.isInteractive = existingGlass.isInteractive
                            clearEffect.tintColor = existingGlass.tintColor
                        } else {
                            clearEffect.isInteractive = true
                        }
                        objc_setAssociatedObject(ev, &appliedClearEffectKey, clearEffect, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
                        ev.effect = clearEffect
                    }
                } else if let saved = objc_getAssociatedObject(ev, &origEffectKey) {
                    ev.effect = (saved is NSNull) ? nil : (saved as? UIVisualEffect)
                    objc_setAssociatedObject(ev, &origEffectKey, nil, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
                    objc_setAssociatedObject(ev, &appliedClearEffectKey, nil, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
                }
            } else if cls.contains("_UIBarBackground") || cls.contains("ScrollPocket") || cls.contains("EdgeEffect") {
                if let platterNode, platterNode.isDescendant(of: view) { continue }
                if clear && !clearStyleLogged {
                    diag.append("\(cls)(\(Int(view.bounds.width))x\(Int(view.bounds.height)))")
                }
                if clear {
                    if objc_getAssociatedObject(view, &origAlphaKey) == nil {
                        objc_setAssociatedObject(view, &origAlphaKey, NSNumber(value: Double(view.alpha)), .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
                    }
                    if view.alpha != 0 { view.alpha = 0 }
                } else if let saved = objc_getAssociatedObject(view, &origAlphaKey) as? NSNumber {
                    view.alpha = CGFloat(saved.doubleValue)
                    objc_setAssociatedObject(view, &origAlphaKey, nil, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
                }
            }
        }

        if clear && !clearStyleLogged && !diag.isEmpty {
            clearStyleLogged = true
            eeveeLog("[EeveeSpotify][Glass] Clear dock inspected bar views: %@", diag.joined(separator: ", "))
        }
        if !clear {
            hasAppliedClearStyle = false
        }
    }

    // Hides bottom gradient/blur scrims sitting behind the tab bar container when Clear Glass Dock is enabled.
    static func applyBottomBackstopVisibility(for stock: UIView) {
        let clear = options.useClearGlass

        if let sublayers = stock.layer.sublayers {
            for layer in sublayers where layer is CAGradientLayer {
                if clear {
                    if objc_getAssociatedObject(layer, &origLayerHiddenKey) == nil {
                        objc_setAssociatedObject(layer, &origLayerHiddenKey, NSNumber(value: layer.isHidden), .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
                    }
                    if !layer.isHidden { layer.isHidden = true }
                } else if let saved = objc_getAssociatedObject(layer, &origLayerHiddenKey) as? NSNumber {
                    layer.isHidden = saved.boolValue
                    objc_setAssociatedObject(layer, &origLayerHiddenKey, nil, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
                }
            }
        }

        let npHost = GlassNowPlayingBar.activeHost
        var ancestor = stock.superview
        for _ in 0..<2 {
            guard let parent = ancestor else { break }
            let parentH = parent.bounds.height
            for sibling in parent.subviews {
                if sibling === stock || sibling is GlassSystemTabBar || sibling is GlassCollapsedDockOverlayView { continue }
                if let npHost, sibling === npHost || npHost.isDescendant(of: sibling) { continue }
                if stock.isDescendant(of: sibling) { continue }
                if parentH > 0, sibling.bounds.height > parentH * 0.55 { continue }

                let cls = NSStringFromClass(type(of: sibling))
                let isBottomZone = parentH <= 0 || (sibling.frame.maxY >= parentH - 24 && sibling.frame.height <= 240)
                let looksLikeBackstop = (sibling.layer is CAGradientLayer)
                    || cls.contains("Gradient")
                    || cls.contains("Scrim")
                    || cls.contains("Shadow")
                    || cls.contains("ScrollPocket")
                    || cls.contains("EdgeEffect")
                    || cls.contains("Backdrop")
                    || (sibling is UIVisualEffectView && !sibling.isUserInteractionEnabled)
                    || (sibling.layer.sublayers?.contains(where: { $0 is CAGradientLayer }) == true && !sibling.isUserInteractionEnabled)
                guard isBottomZone && looksLikeBackstop else { continue }
                if sibling.eeveeFirst(UIControl.self) != nil || sibling.eeveeFirst(UITabBar.self) != nil { continue }

                if clear {
                    if objc_getAssociatedObject(sibling, &origAlphaKey) == nil {
                        objc_setAssociatedObject(sibling, &origAlphaKey, NSNumber(value: Double(sibling.alpha)), .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
                    }
                    if sibling.alpha != 0 { sibling.alpha = 0 }
                } else if let saved = objc_getAssociatedObject(sibling, &origAlphaKey) as? NSNumber {
                    sibling.alpha = CGFloat(saved.doubleValue)
                    objc_setAssociatedObject(sibling, &origAlphaKey, nil, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
                }
            }
            ancestor = parent.superview
        }
    }

    // Toggles iOS 26 UIScrollView.bottomEdgeEffect (the full-width soft blur band behind the floating tab bar).
    static func syncScrollViewBottomEdge(_ scrollView: UIScrollView) {
        guard !(scrollView is UITextView),
              let win = scrollView.window,
              scrollView.bounds.height >= win.bounds.height * 0.45 else { return }

        let clear = options.useClearGlass
        let lastApplied = (objc_getAssociatedObject(scrollView, &appliedEdgeStateKey) as? NSNumber)?.boolValue
        if lastApplied == clear && (!clear || scrollView.bottomEdgeEffect.isHidden) {
            return
        }

        if clear {
            if objc_getAssociatedObject(scrollView, &origEdgeHiddenKey) == nil {
                objc_setAssociatedObject(
                    scrollView,
                    &origEdgeHiddenKey,
                    NSNumber(value: scrollView.bottomEdgeEffect.isHidden),
                    .OBJC_ASSOCIATION_RETAIN_NONATOMIC
                )
            }
            scrollView.bottomEdgeEffect.isHidden = true
            modifiedEdgeScrollViews.add(scrollView)
            objc_setAssociatedObject(scrollView, &appliedEdgeStateKey, NSNumber(value: true), .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        } else {
            if let saved = objc_getAssociatedObject(scrollView, &origEdgeHiddenKey) as? NSNumber {
                scrollView.bottomEdgeEffect.isHidden = saved.boolValue
                objc_setAssociatedObject(scrollView, &origEdgeHiddenKey, nil, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
            }
            modifiedEdgeScrollViews.remove(scrollView)
            objc_setAssociatedObject(scrollView, &appliedEdgeStateKey, NSNumber(value: false), .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        }
    }

    static func syncAllScrollViewBottomEdges(in window: UIWindow) {
        guard needsScrollViewBottomEdgeSync else { return }
        if !options.useClearGlass {
            for sv in modifiedEdgeScrollViews.allObjects {
                syncScrollViewBottomEdge(sv)
            }
            modifiedEdgeScrollViews.removeAllObjects()
            lastSyncedClearWindowState = false
            return
        }

        var queue: [UIView] = [window]
        var idx = 0
        while idx < queue.count {
            let v = queue[idx]
            idx += 1
            if v is UICollectionViewCell || v is UITableViewCell || v is UIVisualEffectView ||
               v is GlassSystemTabBar || v is GlassCollapsedDockOverlayView || v is UITextView {
                continue
            }
            if let sv = v as? UIScrollView {
                syncScrollViewBottomEdge(sv)
            }
            if !v.subviews.isEmpty {
                queue += v.subviews
            }
        }
    }

    private static func applyTint(_ bar: GlassSystemTabBar) {
        let color = options.albumTint == true ? AlbumColor.current?.withAlphaComponent(0.2) : nil
        guard let platter = platter(in: bar) else {
            if !platterLogged, color != nil {
                platterLogged = true
                eeveeLog("[EeveeSpotify][Glass] Tab bar platter not found, tint skipped")
            }
            return
        }
        let host = (platter as? UIVisualEffectView)?.contentView ?? platter
        let film: UIView
        if let existing = objc_getAssociatedObject(bar, &filmKey) as? UIView {
            film = existing
        } else {
            film = UIView()
            film.isUserInteractionEnabled = false
            objc_setAssociatedObject(bar, &filmKey, film, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        }
        if film.superview !== host { host.insertSubview(film, at: 0) }
        film.frame = host.bounds
        film.layer.cornerRadius = host.bounds.height / 2
        film.layer.cornerCurve = .continuous
        if film.backgroundColor != color {
            UIView.animate(withDuration: 0.4) { film.backgroundColor = color }
        }
    }

    private static func platter(in bar: UIView) -> UIView? {
        if let platterView, platterView.isDescendant(of: bar), platterView.bounds.width > 100 { return platterView }
        platterView = bar.eeveeFirst(UIView.self) {
            guard $0 !== bar, $0.bounds.width > 100 else { return false }
            let name = NSStringFromClass(type(of: $0))
            return name.contains("_UITabBarItemPlatterView") || name.hasSuffix("PlatterView")
        }
        return platterView
    }

    private static func rememberTitles(_ titles: [String], of count: Int) {
        let titles = titles.filter { !$0.isEmpty }
        guard titles.count == count, titles != UserDefaults.knownTabs else { return }
        UserDefaults.knownTabs = titles
    }

    // Selects a stock tab, in layers, most-proven first. There is no gesture-replay
    // fallback in any layer. Replaying the item's tap recognizer (the old EeveeFireTap
    // path) invokes TabBarItemElementUI.handleTap out of band, with no real gesture
    // cycle, on items that are hidden and interaction-disabled under the glass bar.
    // Inside the container's didSelect handler the selection itself completes first;
    // the handler then fans the interaction out through SPTTabBarLogger, and a
    // subscriber's page presentation installs a SwiftUI page's bare
    // UIHostingController as the content of the page-context SPNavigationController,
    // tripping the assertion at SPNavigationController.swift:488 (frame- and
    // instruction-verified against the 9.2.2 binary). A synthetic touch event would
    // not be equivalent to a real tap either: UIKit would never deliver one to the
    // hidden, interaction-disabled stock views, and the coordinator's reaction
    // depends on runtime presentation state — so no form of tap replay returns.
    //
    // Layer 1/2 — direct selection through the container's selectedViewController
    // setter, the same internal containment swap Spotify's own programmatic
    // selection funnels through (it never touches the event fan-out). The mapping
    // from the tapped item to a controller is the delicate part. The container's
    // tabViewControllers getter walks its per-index accessor in tab order, and
    // that accessor materializes a tab's view controller on first use — it asks
    // the tab's TabBarItemViewControllerFactory and caches the result in the
    // container's index-keyed dictionary — so an unvisited tab IS present after
    // one read. What the getter skips is an index whose factory produces no
    // controller at all: an action item such as the creation button, which has
    // no page. Those gaps compact the array, so an ordinal maps directly only
    // when there are no gaps (layer 1), when the gap positions are known
    // exactly (layer 2a), or when the gap positions relative to the active tab
    // pin the target's position down (layer 2b, see tabTarget).
    //
    // Layer 2a knows the gap positions exactly: action items are identified
    // off the views themselves (see isActionItem), so when the number of
    // identified action items equals the gap, every page tab's position is
    // ordinal minus the action items before it — wherever the gaps sit,
    // including a gap trailing the active tab, which layer 2b cannot reach.
    // The identified mapping is authoritative and is NOT cross-checked
    // against the items' active appearance: in the SwiftUI Element
    // realization that appearance does not track programmatic selection (it
    // stays on the launch tab after the container's selected view controller
    // has moved), so the round-4 agreement check vetoed correct mappings —
    // on device, the first tap of a session mapped and every later tap was
    // vetoed (appearance position 0 vs selected position 1, which also drove
    // layer 2b's gaps-before-active negative). The container's selected view
    // controller is the only trustworthy selection state, and this
    // arithmetic does not need it. A tap on an identified action item itself
    // selects nothing here: the create menu is driven by handing the touch
    // to the stock item (see GlassSystemTabBar.hitTest), not from this path.
    //
    // Layer 3 — when no controller can be identified, navigate Spotify's own
    // link dispatcher to the tab's URI: the official navigation entry that deep
    // links and push notifications land on, which runs the whole
    // materialize-and-present machinery itself. This needs the tab's identity,
    // taken from the item's accessibility identifier (locale-independent);
    // without one, the tap fails with a log line rather than a guess. On the
    // 9.2.2 device configuration the items carry no such identifier, so this
    // layer never fired there; it stays as a last resort for configurations
    // that do carry one, behind the direct layers.
    static func selectStockTab(_ source: UIView, among stockViews: [UIView]) -> Bool {
        guard let ordinal = stockViews.firstIndex(where: { $0 === source }) else { return false }
        // Burst guard: the same ordinal re-selected within a fraction of a
        // second of a successful selection, while it is still the recorded
        // selection, is feedback (layout -> sync -> selection -> layout),
        // not a user tap — device log 2026-12-14 shows 9/9/~40 repeats at
        // 3-5ms intervals after the create menu closed. A deliberate
        // re-tap later than the window still goes through, so pop-to-root
        // on re-tap keeps working.
        let now = CACurrentMediaTime()
        if ordinal == lastSelectOrdinal, ordinal == lastStockOrdinal, now - lastSelectTime < 0.3 {
            return true
        }
        let stockCount = stockViews.count
        // The anchor for layer 2b is this bar's own record of the current
        // selection (lastStockOrdinal, updated by every selection made
        // through the bar). It used to be the items' active appearance,
        // but that reading does not track programmatic selection in the
        // SwiftUI Element realization — it stays on the launch tab — so
        // arithmetic anchored on it could pin the gaps against the wrong
        // tab and select the wrong page. The record is exact for anything
        // selected through this bar; navigation that bypasses the bar
        // (deep links) can leave it stale, which layer 2b's consistency
        // checks against the identified action items are there to catch.
        let anchorOrdinal = lastStockOrdinal
        let actionOrdinals = actionOrdinals(in: stockViews)

        var fallbackCount: Int?
        for start in [source, stock].compactMap({ $0 }) {
            var responder: UIResponder? = start
            while let current = responder {
                if let container = current as? UIViewController,
                   container.responds(to: NSSelectorFromString("setSelectedViewController:")),
                   let controllers = tabControllers(of: container) {
                    if fallbackCount == nil { fallbackCount = controllers.count }
                    switch tabTarget(in: controllers, ordinal: ordinal, stockCount: stockCount,
                                     anchorOrdinal: anchorOrdinal, actionOrdinals: actionOrdinals,
                                     container: container) {
                    case .controller(let target):
                        container.setValue(target, forKey: "selectedViewController")
                        lastStockOrdinal = ordinal
                        lastSelectOrdinal = ordinal
                        lastSelectTime = CACurrentMediaTime()
                        return true
                    case .actionItem:
                        eeveeLog("[EeveeSpotify][Glass] selectStockTab: ordinal %d is the create item; the create menu is driven by the stock item's own tap handling, not from here", ordinal)
                        return false
                    case .unmappable:
                        break
                    }
                }
                responder = current.next
            }
        }
        // No "the tapped item already reads active, treat as selected"
        // shortcut: the appearance can be stale (see the layer note above),
        // which silently swallowed taps on the launch tab while another tab
        // was actually selected. Re-selecting the current tab goes through
        // the container like any other selection, and the URI layer below
        // covers the no-container case.
        if let uri = stockTabURI(for: source), CustomTabs.navigateStockURI(uri) {
            eeveeLog("[EeveeSpotify][Glass] selectStockTab: ordinal %d opened via URI %@", ordinal, uri)
            lastStockOrdinal = ordinal
            lastSelectOrdinal = ordinal
            lastSelectTime = CACurrentMediaTime()
            return true
        }
        if let fallbackCount {
            eeveeLog(
                "[EeveeSpotify][Glass] selectStockTab: %d controllers for %d stock tabs; ordinal %d not mappable",
                fallbackCount, stockCount, ordinal
            )
        } else {
            eeveeLog("[EeveeSpotify][Glass] selectStockTab: no tab container for ordinal %d/%d", ordinal, stockCount)
        }
        logTabDiagnostics(stockViews: stockViews, actionOrdinals: actionOrdinals)
        return false
    }

    private enum TabTarget {
        case controller(UIViewController)
        case actionItem
        case unmappable
    }

    // Maps a tapped stock item to the container's view controller for it, an
    // action item with no controller at all, or unmappable when the position
    // cannot be determined without guessing. See the layer discussion above
    // selectStockTab.
    private static func tabTarget(in controllers: [UIViewController], ordinal: Int, stockCount: Int,
                                  anchorOrdinal: Int?, actionOrdinals: Set<Int>,
                                  container: UIViewController) -> TabTarget {
        // No gaps: the array is in tab order and the ordinal is the index.
        if controllers.count == stockCount {
            return ordinal < controllers.count ? .controller(controllers[ordinal]) : .unmappable
        }
        let gap = stockCount - controllers.count
        guard gap > 0 else { return .unmappable }

        // Layer 2a: the gap positions are known exactly when the identified
        // action items account for the whole gap. The target's position is
        // then its ordinal minus the action items before it, wherever the
        // gaps sit. The result is returned as-is: no agreement check against
        // the active appearance, whose reading can disagree with the
        // container's actual selection for reasons that say nothing about
        // this mapping (see the layer note above selectStockTab).
        if actionOrdinals.count == gap {
            if actionOrdinals.contains(ordinal) { return .actionItem }
            let pos = ordinal - actionOrdinals.filter { $0 < ordinal }.count
            if pos >= 0, pos < controllers.count {
                eeveeLog(
                    "[EeveeSpotify][Glass] selectStockTab: ordinal %d mapped to position %d via identified action items %@",
                    ordinal, pos, actionOrdinals.sorted().map { String($0) }.joined(separator: ",")
                )
                return .controller(controllers[pos])
            }
        }

        // Layer 2b: with gaps in unknown positions, the target's position
        // shifts by the number of gap items before it. The one measurable
        // quantity is the gaps before the currently selected tab: its
        // ordinal (the anchor — this bar's own selection record, see
        // selectStockTab) minus the selected controller's position in the
        // compacted array. That determines the target's position only when
        // all gaps are known to sit on one side of the selected tab. The
        // anchor must also agree with the identified action items: it
        // cannot be one itself, the identified gaps before it cannot
        // outnumber the gaps the arithmetic places there, and likewise
        // after it — a stale anchor (selection moved by a deep link) is
        // rejected by these checks in the configurations where it would
        // otherwise mis-map.
        guard gap <= 2,
              let anchorOrdinal,
              !actionOrdinals.contains(anchorOrdinal),
              container.responds(to: NSSelectorFromString("selectedViewController")),
              let selected = container.value(forKey: "selectedViewController") as? UIViewController,
              let selectedPos = controllers.firstIndex(of: selected) else { return .unmappable }
        let gapsBeforeActive = anchorOrdinal - selectedPos
        guard gapsBeforeActive >= 0, gapsBeforeActive <= gap,
              actionOrdinals.filter({ $0 < anchorOrdinal }).count <= gapsBeforeActive,
              actionOrdinals.filter({ $0 > anchorOrdinal }).count <= gap - gapsBeforeActive
        else { return .unmappable }
        if ordinal == anchorOrdinal { return .controller(selected) }
        if ordinal > anchorOrdinal, gapsBeforeActive == gap {
            // Every gap is at or before the selected tab, so all later
            // tabs shift by the full gap count.
            let pos = ordinal - gap
            return pos > selectedPos && pos < controllers.count ? .controller(controllers[pos]) : .unmappable
        }
        if ordinal < anchorOrdinal, gapsBeforeActive == 0 {
            // No gap at or before the selected tab, so earlier tabs are
            // unshifted.
            return ordinal < selectedPos ? .controller(controllers[ordinal]) : .unmappable
        }
        return .unmappable
    }

    // The item's model identity as the realized bar exposes it: an
    // accessibility identifier "TabBar.Item.<name>" carried by the item or
    // one of its descendants. It is present in both realizations — the
    // failure diagnostics recorded it on a child view of every item in the
    // SwiftUI Element realization, whose top-level item views are all the
    // same element class — unlike the top-level accessibility identifier,
    // which the items do not carry at all.
    private static func itemIdentity(_ view: UIView) -> String? {
        view.eeveeFirst(UIView.self) {
            ($0.accessibilityIdentifier ?? "").hasPrefix("TabBar.Item.")
        }?.accessibilityIdentifier
    }

    // An item is an action item when any of the identification signals
    // fires. No single signal is trusted to exist in every realization of
    // the bar, so they corroborate each other:
    // - the create menu's own item view class appears in the item's subtree
    //   (the item's top-level class does not distinguish it in the SwiftUI
    //   Element realization, where every item is the same element class);
    // - the item's "TabBar.Item.*" identity was learned from the signal
    //   above on an earlier bar (see actionOrdinals(in:)), so the identity
    //   alone re-identifies it when a later bar's subtrees are realized
    //   differently.
    // Page tabs use the tab bar's element view instead; the create item's
    // view is a passive display view whose open state the menu's state
    // manager drives, with no page behind it.
    static func isActionItem(_ view: UIView) -> Bool {
        let hasCreateItemView = view.eeveeFirst(UIView.self) {
            NSStringFromClass(type(of: $0)).hasSuffix("CreateMenuTabBarItemView")
        } != nil
        if hasCreateItemView { return true }
        if let identity = itemIdentity(view),
           UserDefaults.knownCreateTabIdentities.contains(identity) { return true }
        return false
    }

    // The ordinals of the action items among the stock views, learned as a
    // side effect: the identity of every action item identified by the
    // class signal is remembered (persisted next to the known tab
    // titles), so later bars can be identified by identity alone.
    private static func actionOrdinals(in stockViews: [UIView]) -> Set<Int> {
        let ordinals = Set(stockViews.indices.filter { isActionItem(stockViews[$0]) })
        var known = UserDefaults.knownCreateTabIdentities
        var changed = false
        for ordinal in ordinals {
            if let identity = itemIdentity(stockViews[ordinal]), !known.contains(identity) {
                known.append(identity)
                changed = true
            }
        }
        if changed { UserDefaults.knownCreateTabIdentities = known }
        return ordinals
    }

    // One line per stock item with the properties the mapping layers consult,
    // emitted when a tap fails, so a device log settles what the items
    // actually carry (class, identifiers, title, active/action reads) instead
    // of another round of guessing from afar.
    private static func logTabDiagnostics(stockViews: [UIView], actionOrdinals: Set<Int>) {
        for (index, view) in stockViews.enumerated() {
            let subID = view.eeveeFirst(UIView.self) { !($0.accessibilityIdentifier ?? "").isEmpty }?.accessibilityIdentifier
            eeveeLog(
                "[EeveeSpotify][Glass] tab diag %d: class=%@ a11y=%@ subA11y=%@ title=%@ active=%@ action=%@",
                index,
                NSStringFromClass(type(of: view)),
                view.accessibilityIdentifier ?? "-",
                subID ?? "-",
                label(in: view)?.text ?? "-",
                isActive(view, label: label(in: view)) ? "yes" : "no",
                actionOrdinals.contains(index) ? "yes" : "no"
            )
        }
    }

    // The tab's URI, when the stock item carries one of the tab identifiers
    // the 9.2.2 binary names its tabs by ("home", "search", "your_library").
    // Identifiers are locale-independent, unlike the item titles, which are
    // not in the app bundle's localizations at all. Only URIs present as
    // literal strings in the binary are produced; anything else returns nil
    // and the caller logs the failure instead of guessing.
    private static func stockTabURI(for source: UIView) -> String? {
        let uris = [
            "home": "spotify:home",
            "search": "spotify:search",
            "your_library": "spotify:collection",
            "yourlibrary": "spotify:collection",
            "library": "spotify:collection",
        ]
        var view: UIView? = source
        var depth = 0
        while let current = view, depth < 8 {
            if let id = current.accessibilityIdentifier?.lowercased(), let uri = uris[id] { return uri }
            view = current.superview
            depth += 1
        }
        for sub in source.subviews {
            if let id = sub.accessibilityIdentifier?.lowercased(), let uri = uris[id] { return uri }
        }
        return nil
    }

    private static func tabControllers(of container: UIViewController) -> [UIViewController]? {
        for key in ["tabViewControllers", "viewControllers"] {
            if container.responds(to: NSSelectorFromString(key)),
               let controllers = container.value(forKey: key) as? [UIViewController],
               !controllers.isEmpty {
                return controllers
            }
        }
        return nil
    }

    private static func applyLaunchTab(_ tabs: [UIView], title: (UIView) -> String?, label: (UIView) -> UILabel?) {
        guard !launchTabApplied, tabs.allSatisfy({ !(title($0) ?? "").isEmpty }) else { return }
        launchTabApplied = true
        guard let wanted = options.launchTab,
              let tab = tabs.first(where: { title($0) == wanted }),
              !isActive(tab, label: label(tab)) else { return }
        let fired = selectStockTab(tab, among: tabs)
        eeveeLog("[EeveeSpotify][Glass] Launch tab '%@' %@", wanted, fired ? "opened" : "FAILED")
    }

    private static func isActive(_ tab: UIView, label: UILabel?) -> Bool {
        iconIsActive(tab) == true || label?.textColor.isWhite == true
    }

    // Spotify lays its iPad tab bar out as a short full-width strip, and on iPhone it also shrinks
    // the tab bar strip down to ~49pt whenever a bottom status banner appears (offline / private
    // session / data-saver / slow connection). On iOS 26, UITabBar reserves ~21pt of internal bottom
    // padding on notched iPhones, so giving it only 62pt squashes the 62pt glass platter to ~41pt and
    // deforms icons. Preserve the full normal bar height (e.g. ~83pt on notched iPhones) and let only
    // its transparent internal bottom padding settle gently above the banner text while lifting the
    // mini player by the upward growth so toggling online/offline never squashes or overlaps the dock.
    struct BarFrameLayout: Equatable {
        let frame: CGRect
        let extraTopHeight: CGFloat
        let bottomSink: CGFloat

        // The stock strip already has the right height: use it as-is.
        static func identity(for stockBounds: CGRect) -> BarFrameLayout {
            BarFrameLayout(frame: stockBounds, extraTopHeight: 0, bottomSink: 0)
        }
    }

    // Height of the iOS 26 glass platter. It is both the floor for the
    // bar's height and the baseline the internal bottom padding is
    // measured from, so it lives in exactly one place.
    private static let platterHeight: CGFloat = 62
    // Spotify's shrunken strip height; with the safe area it reconstructs
    // the full bar height when no un-shrunk height has been captured yet.
    private static let stockStripHeight: CGFloat = 49
    // Safe-area bottom above this means a notched device whose bar carries
    // internal bottom padding.
    private static let notchedSafeAreaThreshold: CGFloat = 12
    // Height shortfall below this is layout noise, not a shrunken strip.
    private static let heightTolerance: CGFloat = 0.5
    // Banner gap below the strip must reach this before the bar may sink
    // into it, and the sink keeps this much clearance above the banner.
    private static let bannerSinkMinGap: CGFloat = 8
    private static let bannerSinkClearance: CGFloat = 10
    // Fraction of the internal bottom padding the bar may sink by.
    private static let bannerSinkRatio: CGFloat = 0.72
    // Stock strip this close to the window bottom counts as docked, so its
    // height can be captured as the true full height.
    private static let dockedTolerance: CGFloat = 6

    static func computeBarFrame(
        stockBounds: CGRect,
        stockMaxYInWindow: CGFloat,
        windowHeight: CGFloat,
        windowSafeAreaBottom: CGFloat,
        cachedFullHeight: CGFloat?
    ) -> BarFrameLayout {
        guard stockBounds.height > 0 else {
            return .identity(for: stockBounds)
        }
        let requiredHeight: CGFloat
        if let full = cachedFullHeight, full >= platterHeight {
            requiredHeight = full
        } else if windowSafeAreaBottom > notchedSafeAreaThreshold {
            requiredHeight = max(platterHeight, stockStripHeight + windowSafeAreaBottom)
        } else {
            requiredHeight = platterHeight
        }

        guard stockBounds.height < requiredHeight - heightTolerance else {
            return .identity(for: stockBounds)
        }

        let bannerGapBelow = (windowHeight > 0 && stockMaxYInWindow > 0)
            ? max(0, windowHeight - stockMaxYInWindow)
            : 0
        let internalBottomPadding = max(0, requiredHeight - platterHeight)
        let sink: CGFloat
        if bannerGapBelow >= bannerSinkMinGap && internalBottomPadding > 0 {
            sink = min(internalBottomPadding * bannerSinkRatio,
                       max(0, bannerGapBelow - bannerSinkClearance))
        } else {
            sink = 0
        }

        let frame = CGRect(
            x: stockBounds.minX,
            y: stockBounds.maxY + sink - requiredHeight,
            width: stockBounds.width,
            height: requiredHeight
        )
        // How far the frame grew above the stock strip
        // (= requiredHeight - stockBounds.height - sink, floored at 0).
        let extraTop = max(0, stockBounds.minY - frame.minY)
        return BarFrameLayout(frame: frame, extraTopHeight: extraTop, bottomSink: sink)
    }

    private static func barFrameLayout(in stock: UIView) -> BarFrameLayout {
        let bounds = stock.bounds
        let win = stock.window
        let winH = win?.bounds.height ?? 0
        let winSafeBottom = win?.safeAreaInsets.bottom ?? 0
        let stockMaxYInWin = win.map { stock.convert(bounds, to: $0).maxY } ?? 0
        // Capture the device's true normal un-shrunk tab bar height when docked at screen bottom.
        if winH > 0, stockMaxYInWin >= winH - dockedTolerance, bounds.height >= platterHeight {
            cachedFullBarHeight = bounds.height
        }
        return computeBarFrame(
            stockBounds: bounds,
            stockMaxYInWindow: stockMaxYInWin,
            windowHeight: winH,
            windowSafeAreaBottom: winSafeBottom,
            cachedFullHeight: cachedFullBarHeight
        )
    }

    // Pure geometry helper for the compact centered Liquid Glass pill wrapping Spotify's bottom
    // status banner (Offline Mode / No Internet / Slow Connection / Private Session) without altering banner height.
    static func computeStatusBannerPillFrame(
        bannerBounds: CGRect,
        contentSize: CGSize,
        contentCenterY: CGFloat
    ) -> CGRect {
        guard bannerBounds.width >= 120, bannerBounds.height >= 16, contentSize.width > 0 else {
            return .zero
        }
        let maxW = max(82, bannerBounds.width - 48)
        let pillW = min(maxW, max(82, ceil(contentSize.width) + 28))
        let maxH = max(22, bannerBounds.height)
        let pillH = min(maxH, max(24, ceil(contentSize.height) + 8))
        let pillX = (bannerBounds.width - pillW) / 2
        let pillY = max(0, min(bannerBounds.height - pillH, contentCenterY - pillH / 2))
        return CGRect(x: pillX, y: pillY, width: pillW, height: pillH)
    }

    // When Clear Glass Dock is OFF, render a seamless bottom transition backdrop under the floating
    // status pill that matches the tab bar's light white or dark/AMOLED transition wash instead of
    // leaving a hollow cut-out below an opaque tab bar area.
    private static func syncStatusBannerBackdrop(on bannerBar: UIView, show: Bool) {
        if !show {
            if let backdrop = objc_getAssociatedObject(bannerBar, &bannerBackdropKey) as? UIView {
                backdrop.isHidden = true
            }
            return
        }

        let backdrop: UIView
        let grad: CAGradientLayer
        if let existing = objc_getAssociatedObject(bannerBar, &bannerBackdropKey) as? UIView,
           let existingGrad = existing.layer.sublayers?.first as? CAGradientLayer {
            backdrop = existing
            grad = existingGrad
        } else {
            let v = UIView(frame: bannerBar.bounds)
            v.isUserInteractionEnabled = false
            v.accessibilityElementsHidden = true
            v.backgroundColor = .clear
            EeveeMarkGlassOwnView(v)
            let g = CAGradientLayer()
            g.startPoint = CGPoint(x: 0.5, y: 0.0)
            g.endPoint = CGPoint(x: 0.5, y: 1.0)
            g.locations = [0.0, 0.28, 1.0]
            v.layer.addSublayer(g)
            objc_setAssociatedObject(bannerBar, &bannerBackdropKey, v, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
            backdrop = v
            grad = g
        }

        let baseColor: UIColor = Theme.isLight
            ? .white
            : (Theme.launchAmoled ? .black : Theme.color(0x121212))
        let targetColors: [CGColor] = [
            baseColor.withAlphaComponent(0.92).cgColor,
            baseColor.cgColor,
            baseColor.cgColor,
        ]

        UIView.performWithoutAnimation {
            if backdrop.superview !== bannerBar {
                bannerBar.insertSubview(backdrop, at: 0)
            } else if bannerBar.subviews.first !== backdrop {
                bannerBar.sendSubviewToBack(backdrop)
            }
            backdrop.isHidden = false
            grad.isHidden = false
            if backdrop.frame != bannerBar.bounds {
                backdrop.frame = bannerBar.bounds
            }
            if grad.frame != backdrop.bounds {
                grad.frame = backdrop.bounds
            }
            grad.colors = targetColors
        }
    }

    // Styles Spotify's bottom status banner (LimitedExperienceIndicatorBar: Offline / No Internet /
    // Slow Connection / Private Session) into a compact centered Liquid Glass pill while strictly
    // preserving the banner's original height. Only runs when Liquid Glass is active.
    static func styleStatusBannerBar(_ bannerBar: UIView) {
        guard !GlassStatusBannerState.floating else { return }
        guard bannerBar.window != nil, !bannerBar.isHidden, bannerBar.alpha >= 0.05 else {
            if let pill = objc_getAssociatedObject(bannerBar, &bannerPillKey) as? UIVisualEffectView {
                pill.isHidden = true
            }
            syncStatusBannerBackdrop(on: bannerBar, show: false)
            if activeStatusBannerView === bannerBar || activeStatusBannerView == nil {
                restoreExtendedBannerContentIfNeeded()
                activeStatusBannerView = nil
            }
            return
        }
        guard bannerBar.bounds.width >= 120, bannerBar.bounds.height >= 16 else { return }

        let pillHost = bannerBar.eeveeFirst(UIView.self) {
            $0 !== bannerBar && $0.accessibilityIdentifier == "LimitedExperienceIndicatorBar.BackgroundContainer"
        } ?? bannerBar

        activeStatusBannerView = bannerBar
        bannerBar.clipsToBounds = false
        pillHost.clipsToBounds = false

        let label = findStatusBannerLabel(in: pillHost) ?? findStatusBannerLabel(in: bannerBar)
        // Clear full-width solid bar backgrounds without mutating any banner frame or layout height.
        clearBannerSolidBackgrounds(bannerBar, pillHost: pillHost, label: label)
        // Clear Glass Dock ON: extend page content seamlessly behind the transparent banner.
        // Clear Glass Dock OFF: keep standard non-hollow bottom transition matching the tab bar wash.
        if options.useClearGlass {
            syncStatusBannerBackdrop(on: bannerBar, show: false)
            extendContentBehindStatusBanner(bannerBar)
        } else {
            restoreExtendedBannerContentIfNeeded()
            syncStatusBannerBackdrop(on: bannerBar, show: true)
        }

        guard let label else {
            if let pill = objc_getAssociatedObject(bannerBar, &bannerPillKey) as? UIVisualEffectView {
                pill.isHidden = true
            }
            return
        }

        let uiStyle = Theme.targetInterfaceStyle
        let pill: UIVisualEffectView
        if let existing = objc_getAssociatedObject(bannerBar, &bannerPillKey) as? UIVisualEffectView {
            pill = existing
        } else {
            let effect = UIGlassEffect(style: .regular)
            effect.isInteractive = false
            pill = UIVisualEffectView(effect: effect)
            pill.isUserInteractionEnabled = false
            pill.accessibilityElementsHidden = true
            pill.cornerConfiguration = .capsule()
            EeveeMarkGlassOwnView(pill)
            objc_setAssociatedObject(bannerBar, &bannerPillKey, pill, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        }

        if pill.overrideUserInterfaceStyle != uiStyle {
            pill.overrideUserInterfaceStyle = uiStyle
        }

        if pill.superview !== pillHost {
            pillHost.insertSubview(pill, at: 0)
        } else if pillHost.subviews.first !== pill {
            pillHost.sendSubviewToBack(pill)
        }
        if let backdrop = objc_getAssociatedObject(bannerBar, &bannerBackdropKey) as? UIView,
           backdrop.superview === bannerBar, bannerBar.subviews.first !== backdrop {
            bannerBar.sendSubviewToBack(backdrop)
        }

        let fitLimit = CGSize(width: max(40, pillHost.bounds.width - 72), height: 30)
        let textFit = label.sizeThatFits(fitLimit)
        var contentSize = textFit
        // Include a leading icon next to the status text if Spotify renders one inside the banner.
        if let icon = findBannerLeadingIcon(in: pillHost, label: label) {
            contentSize.width += icon.bounds.width + 6
            contentSize.height = max(contentSize.height, icon.bounds.height)
        }
        let labelCenterY = label.convert(CGPoint(x: label.bounds.midX, y: label.bounds.midY), to: pillHost).y
        let pillFrame = computeStatusBannerPillFrame(
            bannerBounds: pillHost.bounds,
            contentSize: contentSize,
            contentCenterY: labelCenterY
        )
        if pillFrame.width > 0 {
            UIView.performWithoutAnimation {
                pill.isHidden = false
                if pill.frame != pillFrame {
                    pill.frame = pillFrame
                    pill.cornerConfiguration = .capsule()
                }
            }
        }
    }

    static func styleBottomStatusBanner(for stock: UIView) {
        guard !GlassStatusBannerState.floating else { return }
        guard let window = stock.window else { return }
        let winH = window.bounds.height
        let winW = window.bounds.width
        guard winH > 200, winW > 200 else { return }

        let stockWin = stock.convert(stock.bounds, to: window)
        let bannerGapBelow = winH - stockWin.maxY
        guard bannerGapBelow >= 12 else {
            if let oldBanner = activeStatusBannerView {
                if let pill = objc_getAssociatedObject(oldBanner, &bannerPillKey) as? UIVisualEffectView {
                    pill.isHidden = true
                }
                syncStatusBannerBackdrop(on: oldBanner, show: false)
            }
            restoreExtendedBannerContentIfNeeded()
            activeStatusBannerView = nil
            return
        }

        if let active = activeStatusBannerView, active.window === window, !active.isHidden, active.alpha >= 0.05 {
            styleStatusBannerBar(active)
            return
        }

        guard let bannerBar = findBottomStatusBanner(for: stock, stockMaxY: stockWin.maxY, in: window) else {
            return
        }
        styleStatusBannerBar(bannerBar)
    }

    private static func findBottomStatusBanner(
        for stock: UIView,
        stockMaxY: CGFloat,
        in window: UIWindow
    ) -> UIView? {
        let winH = window.bounds.height
        let winW = window.bounds.width
        let npHost = GlassNowPlayingBar.activeHost

        // Fast path: match Spotify's LimitedExperienceIndicatorBar directly under App-Main-Content-View / window.
        if let direct = window.eeveeFirst(UIView.self, where: { v in
            guard !v.isHidden, v.alpha >= 0.05 else { return false }
            if v.accessibilityIdentifier == "LimitedExperienceIndicatorBar" { return true }
            return NSStringFromClass(type(of: v)).contains("LimitedExperienceIndicatorBar")
        }) {
            return direct
        }

        // Fallback: climb up to 8 ancestors (reaching App-Main-Content-View) for future class/id renames.
        var bestBanner: UIView?
        var bestHeight: CGFloat = .greatestFiniteMagnitude
        var ancestor = stock.superview
        for _ in 0..<8 {
            guard let parent = ancestor, !(parent is UIWindow) else { break }
            for sibling in parent.subviews {
                if sibling === stock || sibling is GlassSystemTabBar || sibling is GlassCollapsedDockOverlayView { continue }
                if stock.isDescendant(of: sibling) { continue }
                if let npHost, sibling === npHost || npHost.isDescendant(of: sibling) { continue }
                if sibling.isHidden || sibling.alpha < 0.05 { continue }

                var queue: [UIView] = [sibling]
                var idx = 0
                while idx < queue.count {
                    let cand = queue[idx]
                    idx += 1
                    if cand.isHidden || cand.alpha < 0.05 { continue }
                    if cand is UIScrollView || cand is UITabBar || cand is UIVisualEffectView { continue }
                    let r = cand.convert(cand.bounds, to: window)
                    if r.maxY < stockMaxY - 4 { continue }
                    if r.width >= winW * 0.70,
                       r.minY >= stockMaxY - 10,
                       r.maxY >= winH - 12,
                       r.height >= 16, r.height <= 96 {
                        if findStatusBannerLabel(in: cand) != nil,
                           cand.eeveeFirst(UITabBar.self) == nil,
                           cand.eeveeFirst(UIScrollView.self) == nil {
                            if r.height < bestHeight {
                                bestHeight = r.height
                                bestBanner = cand
                            }
                        }
                    }
                    queue += cand.subviews
                }
            }
            if bestBanner != nil { break }
            ancestor = parent.superview
        }

        return bestBanner
    }

    private static func restoreExtendedBannerContentIfNeeded() {
        guard !extendedBannerConstraints.isEmpty || !extendedBannerClipViews.isEmpty || extendedBannerFrameView != nil else {
            return
        }
        let savedConstraints = extendedBannerConstraints
        let savedClips = extendedBannerClipViews
        extendedBannerConstraints = []
        extendedBannerClipViews = []
        extendedBannerFrameView = nil
        UIView.performWithoutAnimation {
            for entry in savedConstraints where entry.restoresOnClose {
                entry.constraint.constant = entry.baseConstant
            }
            for entry in savedClips {
                entry.view.clipsToBounds = entry.origClips
            }
        }
    }

    private static func extendContentBehindStatusBanner(_ bannerBar: UIView) {
        guard !isExtendingBannerContent,
              let window = bannerBar.window,
              let bannerRoot = bannerBar.superview else { return }
        let winH = window.bounds.height
        let winW = window.bounds.width
        let bannerWin = bannerBar.convert(bannerBar.bounds, to: window)
        let bannerH = bannerWin.height
        guard winH > 200, winW > 200, bannerH >= 16, bannerH <= 110, bannerWin.maxY >= winH - 12 else { return }

        isExtendingBannerContent = true
        defer { isExtendingBannerContent = false }

        let stockRef = self.stock
        let npHost = GlassNowPlayingBar.activeHost

        func containsChrome(_ v: UIView) -> Bool {
            if v === bannerBar || bannerBar.isDescendant(of: v) { return true }
            if let s = stockRef, v === s || s.isDescendant(of: v) { return true }
            if let n = npHost, v === n || n.isDescendant(of: v) { return true }
            return false
        }

        func isBottomClippedContent(_ v: UIView) -> Bool {
            guard !v.isHidden, v.alpha >= 0.05, !containsChrome(v) else { return false }
            let r = v.convert(v.bounds, to: window)
            return r.width >= winW * 0.90 && r.minY <= 12 && r.height >= winH * 0.55 && r.maxY < winH - 2 && r.maxY >= bannerWin.minY - 12
        }

        // Case 1: Independent content sibling under App-Main-Content-View (bannerRoot).
        var targetContent: UIView? = bannerRoot.subviews.first(where: isBottomClippedContent)
        var targetContainer: UIView = bannerRoot

        // Case 2: Content container lives inside the tab bar host container (S2) alongside TabBarContainer & NowPlayingBar.
        if targetContent == nil, let s = stockRef {
            var cur = s.superview
            while let p = cur, p !== bannerRoot, !(p is UIWindow) {
                let pr = p.convert(p.bounds, to: window)
                if pr.width >= winW * 0.90, pr.height >= winH * 0.55, p.subviews.count >= 2 {
                    if let hit = p.subviews.first(where: isBottomClippedContent) {
                        targetContent = hit
                        targetContainer = p
                        break
                    }
                }
                cur = p.superview
            }
        }

        // Record clipsToBounds relaxation along the ancestor chain from targetContainer up to bannerRoot
        // so content extended past targetContainer's 904pt bottom is never clipped away.
        func relaxClipsToBounds(from view: UIView) {
            var cur: UIView? = view
            while let node = cur {
                if node.clipsToBounds {
                    if !extendedBannerClipViews.contains(where: { $0.view === node }) {
                        extendedBannerClipViews.append((node, true))
                    }
                    node.clipsToBounds = false
                }
                if node === bannerRoot || node is UIWindow { break }
                cur = node.superview
            }
        }

        if let content = targetContent {
            let contentWin = content.convert(content.bounds, to: window)
            let delta = min(bannerH + 4, max(0, winH - contentWin.maxY))
            if delta > 1 {
                relaxClipsToBounds(from: targetContainer)
                var appliedConstraint = false

                // Search constraints on targetContainer and bannerRoot affecting content's bottom edge.
                let searchHosts: [UIView] = (targetContainer === bannerRoot) ? [bannerRoot] : [targetContainer, bannerRoot]
                for host in searchHosts where !appliedConstraint {
                    let hostIsFullScreen = host.convert(host.bounds, to: window).maxY >= winH - 4
                    for c in host.constraints where c.isActive {
                        let firstIsContentBottom = (c.firstItem as? UIView) === content && c.firstAttribute == .bottom
                        let secondIsContentBottom = (c.secondItem as? UIView) === content && c.secondAttribute == .bottom
                        guard firstIsContentBottom || secondIsContentBottom else { continue }

                        let otherView = (firstIsContentBottom ? c.secondItem : c.firstItem) as? UIView
                        let otherAttr = firstIsContentBottom ? c.secondAttribute : c.firstAttribute
                        let linkedToBanner = (otherView === bannerBar)
                        let linkedToHostBottom = (otherView === host && otherAttr == .bottom)
                        guard linkedToBanner || linkedToHostBottom else { continue }

                        let restoresOnClose = linkedToBanner || !hostIsFullScreen
                        if !extendedBannerConstraints.contains(where: { $0.constraint === c }) {
                            extendedBannerConstraints.append((c, c.constant, restoresOnClose))
                        }

                        UIView.performWithoutAnimation {
                            if linkedToHostBottom && hostIsFullScreen {
                                c.constant = 0
                            } else if firstIsContentBottom {
                                c.constant += delta
                            } else {
                                c.constant -= delta
                            }
                            host.setNeedsLayout()
                            host.layoutIfNeeded()
                        }
                        appliedConstraint = true
                        break
                    }
                }

                if !appliedConstraint && content.translatesAutoresizingMaskIntoConstraints {
                    UIView.performWithoutAnimation {
                        var f = content.frame
                        f.size.height += delta
                        content.frame = f
                    }
                    extendedBannerFrameView = content
                }
            }

            if content.superview === bannerRoot,
               let contentIdx = bannerRoot.subviews.firstIndex(of: content),
               let bannerIdx = bannerRoot.subviews.firstIndex(of: bannerBar),
               bannerIdx < contentIdx {
                bannerRoot.insertSubview(bannerBar, aboveSubview: content)
            }
        }
    }

    private static func findStatusBannerLabel(in root: UIView) -> UILabel? {
        root.eeveeFirst(UILabel.self) { lbl in
            guard !lbl.isHidden, lbl.alpha > 0.05 else { return false }
            let text = (lbl.text ?? lbl.attributedText?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty, text.count <= 48 else { return false }
            return lbl.bounds.height >= 8 && lbl.bounds.height <= 36
        }
    }

    private static func findBannerLeadingIcon(in bannerView: UIView, label: UILabel) -> UIView? {
        bannerView.eeveeFirst(UIView.self) { v in
            guard v !== bannerView, v !== label, !v.isHidden, v.alpha > 0.05 else { return false }
            guard (v is UIImageView) || NSStringFromClass(type(of: v)).contains("IconView") else { return false }
            return v.bounds.width >= 8 && v.bounds.width <= 24 && v.bounds.height >= 8 && v.bounds.height <= 24
        }
    }

    private static func clearBannerSolidBackgrounds(_ bannerBar: UIView, pillHost: UIView, label: UILabel?) {
        func intercept(_ view: UIView) {
            if objc_getAssociatedObject(view, &bannerInterceptedKey) == nil {
                objc_setAssociatedObject(view, &bannerInterceptedKey, true, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
                _ = EeveeInterceptBackground(view) { _ in }
            }
            if view.backgroundColor != .clear { view.backgroundColor = .clear }
            if view.layer.backgroundColor != nil { view.layer.backgroundColor = nil }
            if let sublayers = view.layer.sublayers {
                for layer in sublayers {
                    if layer.delegate is UIView { continue }
                    if layer is CAGradientLayer || layer is CAShapeLayer {
                        if !layer.isHidden { layer.isHidden = true }
                    } else if layer.backgroundColor != nil {
                        layer.backgroundColor = nil
                    }
                }
            }
        }

        intercept(bannerBar)
        if pillHost !== bannerBar {
            intercept(pillHost)
        }

        let ownBackdrop = objc_getAssociatedObject(bannerBar, &bannerBackdropKey) as? UIView
        var queue = bannerBar.subviews
        var idx = 0
        while idx < queue.count {
            let sub = queue[idx]
            idx += 1
            if sub === ownBackdrop || sub === label || sub is UILabel || sub is UIImageView || sub is UIVisualEffectView { continue }
            let cls = NSStringFromClass(type(of: sub))
            if cls.contains("IconView") || cls.contains("SPTEncoreLabel") { continue }
            if sub === pillHost || sub.bounds.width >= bannerBar.bounds.width * 0.65 || sub.backgroundColor != nil || sub.layer.backgroundColor != nil {
                intercept(sub)
            }
            queue += sub.subviews
        }
    }

    // How much taller the glass bar had to grow upward past Spotify's current strip, so the now-playing
    // bar moves up by the exact same amount and keeps its usual gap above the tab bar.
    static var extraHeight: CGFloat {
        guard let stock else { return 0 }
        return barFrameLayout(in: stock).extraTopHeight
    }

    private static func barFrame(in stock: UIView) -> CGRect {
        barFrameLayout(in: stock).frame
    }

    // On iPad split view, Spotify narrows the left tab bar container while keeping a regular horizontal size class.
    // Measure actual inline title widths so side-by-side mini player layouts keep labels when they fit (e.g. ~360pt
    // with 4 short CJK titles), while narrower split widths (~294pt) cleanly switch to icon-only until width recovers.
    static func shouldAutoHideLabels(barWidth: CGFloat, titles: [String]) -> Bool {
        guard UIDevice.current.userInterfaceIdiom == .pad, barWidth >= 100, !titles.isEmpty else { return false }
        let font = UIFont.systemFont(ofSize: 13, weight: .medium)
        let textWidth = titles.reduce(CGFloat(0)) { partial, label in
            partial + (label as NSString).size(withAttributes: [.font: font]).width
        }
        let requiredWidth = textWidth + CGFloat(titles.count) * 44 + 28
        return barWidth < requiredWidth
    }

    static func scheduleNarrowLabelSyncIfNeeded(for bar: GlassSystemTabBar) {
        guard !isSyncing, let stock = bar.stock, !bar.sources.isEmpty else { return }
        let titles: [String] = bar.sources.enumerated().map { idx, source in
            if let items = bar.items, idx < items.count,
               let text = items[idx].accessibilityLabel ?? items[idx].title, !text.isEmpty {
                return text
            }
            switch source {
            case .stock(let tab): return label(in: tab)?.text ?? ""
            case .custom(let tab): return tab.displayTitle
            }
        }
        let wantHidden = options.hideLabels || shouldAutoHideLabels(barWidth: bar.bounds.width, titles: titles)
        guard wantHidden != bar.effectiveHideLabels else { return }
        DispatchQueue.main.async { [weak stock] in
            guard let stock else { return }
            sync(stock)
        }
    }

    private static func applyBarAppearance(_ bar: GlassSystemTabBar) {
        let style = Theme.targetInterfaceStyle
        if bar.overrideUserInterfaceStyle != style {
            bar.overrideUserInterfaceStyle = style
        }
        let selectedTint: UIColor = Theme.isLight
            ? (UserDefaults.accentRGB >= 0 ? Theme.accent : UIColor(red: 0.08, green: 0.66, blue: 0.29, alpha: 1))
            : Theme.accent
        if bar.tintColor != selectedTint {
            bar.tintColor = selectedTint
        }
        let unselectedTint: UIColor? = Theme.isLight ? UIColor(white: 0.28, alpha: 0.92) : nil
        if bar.unselectedItemTintColor != unselectedTint {
            bar.unselectedItemTintColor = unselectedTint
        }
    }

    private static func systemBar(on stock: UIView) -> GlassSystemTabBar {
        if let bar = objc_getAssociatedObject(stock, &barKey) as? GlassSystemTabBar {
            activeSystemBar = bar
            return bar
        }
        let bar = GlassSystemTabBar(frame: barFrame(in: stock))
        bar.isHidden = true
        EeveeMarkGlassOwnView(bar)
        applyBarAppearance(bar)
        bar.delegate = bar
        bar.stock = stock
        activeSystemBar = bar
        // The bar is a touch taller than Spotify's strip on iPad, so it must not be clipped away.
        stock.clipsToBounds = false
        retries = 0
        waitRetries = 0
        waitScheduled = false
        revealedWhileInactive = false
        fallbackToStock = false
        EeveeSetLiquidGlassTabBarActive(true)
        objc_setAssociatedObject(stock, &barKey, bar, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        stock.addSubview(bar)
        return bar
    }

    private static func tabRow(in stock: UIView) -> UIStackView? {
        if let row, row.isDescendant(of: stock), row.arrangedSubviews.count >= 3 { return row }
        row = firstRow(in: stock)
        return row
    }

    // The stock create item itself, for touches that belong to it
    // regardless of where they land (closing the menu from a tap on
    // another item): the hit is taken at the item's center.
    static func createItemHit(in stock: UIView, event: UIEvent?) -> UIView? {
        guard let row = tabRow(in: stock) else { return nil }
        let tabs = row.arrangedSubviews.filter { !$0.isHidden && $0.bounds.width >= 20 }
        guard let item = tabs.first(where: { isActionItem($0) }) else { return nil }
        return item.hitTest(CGPoint(x: item.bounds.midX, y: item.bounds.midY), with: event)
    }

    // Whether the create menu is currently open, read from the stock
    // create item's own open state (see createItemIsOpen).
    static func createMenuOpen(in stock: UIView) -> Bool {
        guard let row = tabRow(in: stock) else { return false }
        let tabs = row.arrangedSubviews.filter { !$0.isHidden && $0.bounds.width >= 20 }
        guard let item = tabs.first(where: { isActionItem($0) }) else { return false }
        return createItemIsOpen(item)
    }

    private static func firstRow(in view: UIView) -> UIStackView? {
        var queue = view.subviews
        while !queue.isEmpty {
            let next = queue.removeFirst()
            if let stack = next as? UIStackView, stack.arrangedSubviews.count >= 3 { return stack }
            if !(next is GlassSystemTabBar) { queue += next.subviews }
        }
        return nil
    }

    private static func label(in item: UIView) -> UILabel? {
        if let cached = tabLabelCache.object(forKey: item), cached.isDescendant(of: item), !(cached.text ?? "").isEmpty {
            return cached
        }
        let found = item.eeveeFirst(UILabel.self) { !($0.text ?? "").isEmpty }
        if let found {
            tabLabelCache.setObject(found, forKey: item)
        }
        return found
    }

    private static func iconView(in item: UIView, requireLayout: Bool = true) -> UIView? {
        if let cached = tabIconCache.object(forKey: item), cached.isDescendant(of: item) {
            return (!requireLayout || cached.bounds.width >= 2) ? cached : nil
        }
        if let rawIcon = item.eeveeFirst(UIView.self, where: { NSStringFromClass(type(of: $0)) == "SPTEncoreIconView" }) {
            tabIconCache.setObject(rawIcon, forKey: item)
            return (!requireLayout || rawIcon.bounds.width >= 2) ? rawIcon : nil
        }
        return nil
    }

    private static func iconIsActive(_ item: UIView) -> Bool? {
        guard let icon = iconView(in: item, requireLayout: false),
              icon.responds(to: NSSelectorFromString("isActive")) else { return nil }
        return icon.value(forKey: "isActive") as? Bool
    }

    private struct IconKey: Hashable {
        let title: String
        let active: Bool
        var file: String { active ? "\(title)-active" : title }
    }

    // Disk icons stand in until a live render replaces them, or for good once live renders keep failing.
    private static func glyph(of item: UIView, title: String?, active: Bool, isActive: Bool) -> UIImage? {
        guard let title else { return nil }
        let key = IconKey(title: title, active: active)
        if let cached = iconCache[key] { return cached }
        let stored = TabIconStore.load(key.file)
        guard stored == nil || liveMisses[key, default: 0] < 20 else { return stored }
        guard let liveIcon = iconView(in: item, requireLayout: true) else {
            return stored
        }
        if let image = EeveeEncoreIconImage(liveIcon, active) ?? (isActive == active ? EeveeRenderTemplate(liveIcon) : nil) {
            TabIconStore.save(image, for: key.file)
            iconCache[key] = image
            return image
        }
        liveMisses[key, default: 0] += 1
        return stored
    }
}

class GlassTabBarViewHook: ClassHook<UIView> {
    typealias Group = GlassTabBarGroup
    static let targetName = "_TtC23NavigationUI_TabBarImpl10TabBarView"

    func layoutSubviews() {
        orig.layoutSubviews()
        guard #available(iOS 26.0, *) else { return }
        activateGlassCustomTabs()
        GlassTabBar.meter.measure { GlassTabBar.sync(target) }
    }

    func pointInside(_ point: CGPoint, withEvent event: UIEvent?) -> Bool {
        if orig.pointInside(point, withEvent: event) { return true }
        guard #available(iOS 26.0, *) else { return false }
        for sub in target.subviews where !sub.isHidden && sub.alpha > 0.05 && sub.isUserInteractionEnabled {
            if sub is GlassSystemTabBar || sub is GlassCollapsedDockOverlayView {
                let converted = sub.convert(point, from: target)
                // The glass bar only ever claims points inside its own
                // bounds (its frame is the intended extension over the
                // stock strip). The collapsed overlay is exempt: its
                // hitTest already checks the point against its buttons
                // and the Now Playing host's bounds, which can extend
                // past the overlay's own frame.
                if sub is GlassSystemTabBar, !sub.bounds.contains(converted) {
                    continue
                }
                if sub.hitTest(converted, with: event) != nil {
                    return true
                }
            }
        }
        return false
    }
}

class GlassTabBarContainerHook: ClassHook<UIViewController> {
    typealias Group = GlassTabBarGroup
    static let targetName = "_TtC23NavigationUI_TabBarImpl19TabBarContainerImpl"

    func setSelectedViewController(_ controller: UIViewController) {
        orig.setSelectedViewController(controller)
        guard #available(iOS 26.0, *) else { return }
        if GlassDockCollapse.isCollapsed {
            GlassDockCollapse.setCollapsed(false, animated: true)
        }
        DispatchQueue.main.async {
            CustomTabs.recheckSelection()
            guard let stock = GlassTabBar.stock else { return }
            GlassTabBar.meter.measure { GlassTabBar.sync(stock) }
            if GlassTabBar.needsScrollViewBottomEdgeSync, let window = stock.window {
                GlassTabBar.syncAllScrollViewBottomEdges(in: window)
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            guard let stock = GlassTabBar.stock, let window = stock.window else { return }
            GlassTabBar.applyBottomBackstopVisibility(for: stock)
            GlassTabBar.styleBottomStatusBanner(for: stock)
            if GlassTabBar.needsScrollViewBottomEdgeSync {
                GlassTabBar.syncAllScrollViewBottomEdges(in: window)
            }
        }
    }
}

struct CustomTabsGroup: HookGroup {}

enum CustomTabs {
    static weak var dispatcher: NSObject?
    fileprivate(set) static var available = false
    fileprivate(set) static var didLogFirstActivationCheck = false
    fileprivate(set) static var activationRetries = 0
    fileprivate(set) static var activationRetryPending = false
    private(set) static var selectedKey: String?
    private static weak var page: UIViewController?
    private static var watch: Timer?
    private static let navigateShort = NSSelectorFromString("navigateToURI:options:interactionID:")
    private static let navigateFull = NSSelectorFromString("navigateToURI:options:reason:completionHandler:resultHandler:")

    // Spotify's own link dispatcher keeps the URI in-app; the system route would ask to open the other Spotify install.
    static func open(_ tab: CustomTab) {
        guard let url = URL(string: tab.uri) else {
            eeveeLog("[EeveeSpotify][CustomTabs] '%@' has an invalid URI %@", tab.title, tab.uri)
            return
        }
        guard let dispatcher else {
            eeveeLog("[EeveeSpotify][CustomTabs] '%@' not opened: link dispatcher not captured yet", tab.title)
            return
        }
        if dispatcher.responds(to: navigateShort) {
            typealias Navigate = @convention(c) (NSObject, Selector, NSURL, Int64, AnyObject?) -> Void
            unsafeBitCast(dispatcher.method(for: navigateShort), to: Navigate.self)(dispatcher, navigateShort, url as NSURL, 0, nil)
        } else if dispatcher.responds(to: navigateFull) {
            let reason: AnyObject? = {
                guard let reasonClass = NSClassFromString("SPTUBINavigationReason") else { return nil }
                let allocSel = NSSelectorFromString("alloc")
                let initSel = NSSelectorFromString("initWithSourceApplication:interactionID:")
                guard reasonClass.responds(to: allocSel), reasonClass.instancesRespond(to: initSel) else { return nil }
                guard let msgSend = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "objc_msgSend") else { return nil }
                typealias AllocFn = @convention(c) (AnyClass, Selector) -> Unmanaged<AnyObject>
                let allocFn = unsafeBitCast(msgSend, to: AllocFn.self)
                let raw = allocFn(reasonClass, allocSel)
                typealias InitFn = @convention(c) (Unmanaged<AnyObject>, Selector, AnyObject?, AnyObject?) -> Unmanaged<AnyObject>?
                let initFn = unsafeBitCast(msgSend, to: InitFn.self)
                // Objective-C init consumes `raw` even when returning nil; never release `raw` again.
                guard let result = initFn(raw, initSel, nil, nil) else {
                    return nil
                }
                return result.takeRetainedValue()
            }()
            guard let reason else {
                eeveeLog("[EeveeSpotify][CustomTabs] '%@' not opened: navigation reason could not be created", tab.title)
                return
            }
            typealias Navigate = @convention(c) (NSObject, Selector, NSURL, Int64, AnyObject?, AnyObject?, AnyObject?) -> Void
            unsafeBitCast(dispatcher.method(for: navigateFull), to: Navigate.self)(dispatcher, navigateFull, url as NSURL, 0, reason, nil, nil)
        } else {
            eeveeLog("[EeveeSpotify][CustomTabs] '%@' not opened: link dispatcher has no known navigation method", tab.title)
            return
        }
        select(tab)
    }

    // Opens a stock tab through the link dispatcher — the same official
    // navigation entry deep links land on — for the cases where the tab's
    // view controller cannot be identified in the tab container (see
    // GlassTabBar.selectStockTab). Unlike open(_:), this does not touch the
    // custom-tab selection state: the destination is a stock tab, and the
    // caller has already cleared any custom selection. Returns whether the
    // navigation was dispatched.
    static func navigateStockURI(_ uri: String) -> Bool {
        guard let url = URL(string: uri) else { return false }
        guard let dispatcher else {
            eeveeLog("[EeveeSpotify][Glass] Stock tab %@ not opened: link dispatcher not captured yet", uri)
            return false
        }
        if dispatcher.responds(to: navigateShort) {
            typealias Navigate = @convention(c) (NSObject, Selector, NSURL, Int64, AnyObject?) -> Void
            unsafeBitCast(dispatcher.method(for: navigateShort), to: Navigate.self)(dispatcher, navigateShort, url as NSURL, 0, nil)
            return true
        } else if dispatcher.responds(to: navigateFull) {
            let reason: AnyObject? = {
                guard let reasonClass = NSClassFromString("SPTUBINavigationReason") else { return nil }
                let allocSel = NSSelectorFromString("alloc")
                let initSel = NSSelectorFromString("initWithSourceApplication:interactionID:")
                guard reasonClass.responds(to: allocSel), reasonClass.instancesRespond(to: initSel) else { return nil }
                guard let msgSend = dlsym(dlopen(nil, RTLD_LAZY), "objc_msgSend") else { return nil }
                typealias AllocFn = @convention(c) (AnyClass, Selector) -> Unmanaged<AnyObject>
                let allocFn = unsafeBitCast(msgSend, to: AllocFn.self)
                let raw = allocFn(reasonClass, allocSel)
                typealias InitFn = @convention(c) (Unmanaged<AnyObject>, Selector, AnyObject?, AnyObject?) -> Unmanaged<AnyObject>?
                let initFn = unsafeBitCast(msgSend, to: InitFn.self)
                guard let result = initFn(raw, initSel, nil, nil) else {
                    raw.release()
                    return nil
                }
                return result.takeRetainedValue()
            }()
            guard let reason else {
                eeveeLog("[EeveeSpotify][Glass] Stock tab %@ not opened: navigation reason could not be created", uri)
                return false
            }
            typealias Navigate = @convention(c) (NSObject, Selector, NSURL, Int64, AnyObject?, AnyObject?, AnyObject?) -> Void
            unsafeBitCast(dispatcher.method(for: navigateFull), to: Navigate.self)(dispatcher, navigateFull, url as NSURL, 0, reason, nil, nil)
            return true
        } else {
            eeveeLog("[EeveeSpotify][Glass] Stock tab %@ not opened: link dispatcher has no known navigation method", uri)
            return false
        }
    }

    // The page is pushed on the current Spotify tab, so the custom tab stays selected only while that page is on screen.
    private static func select(_ tab: CustomTab) {
        selectedKey = tab.key
        page = nil
        watch?.invalidate()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) {
            guard selectedKey == tab.key else { return }
            page = topController()
            watch?.invalidate()
            // The page is captured once, up front. At the old 0.5s
            // cadence, a not-yet-captured page repeated the full
            // scene/window walk in topController() on every tick; now
            // the walk only repeats (at a thinned 2s cadence) while the
            // capture is still missing, and tab switches re-run the
            // check immediately via recheckSelection().
            watch = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { _ in
                recheckSelection(captureIfNeeded: true)
            }
            watch?.fire()
        }
    }

    // Drops the custom-tab selection once the pushed page's view has
    // left its window (popped, or its tab switched away). Driven by the
    // watch timer and, as an event, by tab-selection changes.
    static func recheckSelection(captureIfNeeded: Bool = false) {
        guard selectedKey != nil else { return }
        guard let current = page else {
            if captureIfNeeded {
                page = topController()
            }
            return
        }
        guard current.view.window == nil else { return }
        deselect()
    }

    static func deselect() {
        guard selectedKey != nil else { return }
        selectedKey = nil
        page = nil
        watch?.invalidate()
        watch = nil
        if #available(iOS 26.0, *), let stock = GlassTabBar.stock { GlassTabBar.sync(stock) }
    }

    private static func topController() -> UIViewController? {
        let window = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows).first(where: \.isKeyWindow)
        var controller = window?.rootViewController
        while let current = controller {
            if let presented = current.presentedViewController { controller = presented; continue }
            if let nav = current as? UINavigationController, let top = nav.topViewController { controller = top; continue }
            if let visible = current.children.last(where: { $0.viewIfLoaded?.window != nil && $0.view.bounds.height > 300 }) {
                controller = visible
                continue
            }
            return current
        }
        return nil
    }

    static func capture(_ object: NSObject, _ via: String) {
        guard dispatcher !== object else { return }
        dispatcher = object
        eeveeLog("[EeveeSpotify][CustomTabs] Link dispatcher captured via %@", via)
    }
}

class LinkDispatcherHook: ClassHook<NSObject> {
    typealias Group = CustomTabsGroup
    static let targetName = "SPTLinkDispatcherImplementation"

    // Primary capture: the dispatcher is a single app-lifetime service,
    // so take the instance as it is constructed. With custom tabs
    // configured, the group is armed from the tweak's init, before
    // Spotify builds its services, and this capture lands at
    // construction; the previous design's earliest capture was
    // setMainUILoaded, a one-shot that had already fired whenever the
    // arming landed late (device log 2026-12-02: armed at the tab bar's
    // first layout, custom tabs dead until an unrelated navigation).
    // The initializer's shape is the same on 9.2.2 and 9.2.4 (verified
    // in both binaries). The lifecycle/navigation captures below stay
    // as backstops for armings that land after construction.
    func initWithLoginNotifier(_ loginNotifier: AnyObject?, logoutNotifier: AnyObject?, alertQueue: AnyObject?, URISubtypeRegistry: AnyObject?, externalLinkHandler: AnyObject?, thirdPartyAuthLoginPromptEnabled: Bool) -> Target {
        let instance = orig.initWithLoginNotifier(loginNotifier, logoutNotifier: logoutNotifier, alertQueue: alertQueue, URISubtypeRegistry: URISubtypeRegistry, externalLinkHandler: externalLinkHandler, thirdPartyAuthLoginPromptEnabled: thirdPartyAuthLoginPromptEnabled)
        CustomTabs.capture(instance, "init")
        return instance
    }

    func setMainUILoaded(_ loaded: Bool) {
        orig.setMainUILoaded(loaded)
        CustomTabs.capture(target, "setMainUILoaded")
    }

    // Only the reason/completionHandler/resultHandler variant exists on
    // the dispatcher (9.2.2 and 9.2.4 alike); the options:interactionID:
    // variant this hook used to declare is not one of its methods and
    // only produced a hook failure at every activation.
    func navigateToURI(_ uri: NSURL, options: Int64, reason: AnyObject?, completionHandler: AnyObject?, resultHandler: AnyObject?) {
        CustomTabs.capture(target, "navigation")
        orig.navigateToURI(uri, options: options, reason: reason, completionHandler: completionHandler, resultHandler: resultHandler)
    }
}

func activateGlassCustomTabs() {
    guard !CustomTabs.available else { return }
    let glass = LiquidGlass.launchOptions
    let count = UserDefaults.tabBarOptions.customTabs.count
    // One-time breadcrumb: a device log (2026-12-02) showed this call
    // arming only at the tab bar's first layout (~28 s after the
    // tweak-init call), by which time the one-shot setMainUILoaded
    // capture had already fired and every custom tab stayed dead until
    // an unrelated navigation captured the dispatcher. Which guard the
    // init call stopped at was not recorded; this line records the
    // first call's inputs so the next log settles it.
    if !CustomTabs.didLogFirstActivationCheck {
        CustomTabs.didLogFirstActivationCheck = true
        let raw = UserDefaults.standard.data(forKey: "eeveeTabBarOptions")
        eeveeLog("[EeveeSpotify][CustomTabs] first activation check: glass enabled=%d tabBar=%d tabs=%d storedBlobPresent=%d storedBlobBytes=%d",
                 glass.enabled ? 1 : 0, glass.tabBar ? 1 : 0, count,
                 raw != nil ? 1 : 0, raw?.count ?? -1)
    }
    guard glass.enabled, glass.tabBar else { return }
    guard count > 0 else {
        // An empty read is not necessarily a lagging one: a later
        // 2026-12-02 device log showed the stored blob itself was
        // 43 bytes with zero tabs (an install whose data had not
        // carried over) until a settings save rewrote it at 135 bytes
        // with one tab, which the options-change observer then armed
        // on. These re-checks only cover the first seconds after
        // launch as insurance; saves are covered by the observer.
        // Nothing is armed while the list reads empty, so the
        // zero-tab contract is unchanged.
        if CustomTabs.activationRetries < 3, !CustomTabs.activationRetryPending {
            CustomTabs.activationRetries += 1
            CustomTabs.activationRetryPending = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                CustomTabs.activationRetryPending = false
                activateGlassCustomTabs()
            }
        }
        return
    }
    guard #available(iOS 26.0, *) else { return }
    let start = CFAbsoluteTimeGetCurrent()
    let found = NSClassFromString(LinkDispatcherHook.targetName) != nil
    if found {
        CustomTabsGroup().activate()
        CustomTabs.available = true
    }
    eeveeLog("[EeveeSpotify][CustomTabs] %d tabs, link dispatcher %@ (%.2f ms)", count, found ? "hooked" : "MISSING, custom tabs hidden",
             (CFAbsoluteTimeGetCurrent() - start) * 1000)
}
