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

    override func layoutSubviews() {
        super.layoutSubviews()
        GlassTabBar.applyGlassStyle(self)
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        if bottomSink > 0, point.y > bounds.height - bottomSink {
            return nil
        }
        return super.hitTest(point, with: event)
    }

    func tabBar(_ tabBar: UITabBar, didSelect item: UITabBarItem) {
        if sources.isEmpty, let stock {
            GlassTabBar.sync(stock)
        }
        guard let index = items?.firstIndex(of: item), index < sources.count else { return }
        switch sources[index] {
        case .stock(let source):
            CustomTabs.deselect()
            if !EeveeFireTap(source) {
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
    private static var fallbackToStock = false
    private static var earlyHooksInstalled = false
    private static var filmKey: UInt8 = 0
    private static var origEffectKey: UInt8 = 0
    private static var appliedClearEffectKey: UInt8 = 0
    private static var origAlphaKey: UInt8 = 0
    private static var origLayerHiddenKey: UInt8 = 0
    private static var origEdgeHiddenKey: UInt8 = 0
    private static var appliedEdgeStateKey: UInt8 = 0
    private static var isApplyingGlassStyle = false
    private static var clearStyleLogged = false
    private static var lastSyncedClearWindowState: Bool?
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
            let shownTitle = options.hideLabels ? nil : entry.displayTitle
            let item = UITabBarItem(title: shownTitle, image: img, tag: idx)
            item.selectedImage = selImg
            resolvedItems.append(item)
        }

        let initialIndex = options.launchTab.flatMap { wanted in
            entries.firstIndex { $0.customTab == nil && $0.title == wanted }
        } ?? 0
        let layout = barFrameLayout(in: stock)

        UIView.performWithoutAnimation {
            suppressStockChrome(in: stock, bar: bar)
            bar.bottomSink = layout.bottomSink
            if bar.frame != layout.frame {
                bar.frame = layout.frame
            }
            applyBarAppearance(bar)
            bar.isHidden = GlassDockCollapse.isCollapsed
            bar.alpha = GlassDockCollapse.isCollapsed ? 0 : 1
            bar.setItems(resolvedItems, animated: false)
            if initialIndex < resolvedItems.count {
                bar.selectedItem = resolvedItems[initialIndex]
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
        row.superview?.setNeedsLayout()
        row.superview?.layoutIfNeeded()
        row.layoutIfNeeded()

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

        let seamlessAdopt = bar.isPrewarmed
            && !bar.hasRevealed
            && appliedOptions == options
            && bar.prewarmedKeys == sourceKeys
            && (bar.items?.count == sources.count)

        if seamlessAdopt {
            bar.sources = sources
        } else if sources != bar.sources || appliedOptions != options {
            if GlassDockCollapse.isCollapsed {
                GlassDockCollapse.setCollapsed(false, animated: false)
            }
            bar.sources = sources
            appliedOptions = options
            platterView = nil
            cachedExpandedPlatterWinRect = nil
            let newItems: [UITabBarItem] = zip(sources, activeFlags).enumerated().map { idx, pair in
                let (entry, active) = pair
                let item = UITabBarItem(title: options.hideLabels ? nil : name(entry), image: nil, tag: idx)
                switch entry {
                case .custom(let tab):
                    item.image = tab.outlineImage
                    item.selectedImage = tab.image
                case .stock(let source):
                    let stockTitle = title(source)
                    let normal = glyph(of: source, title: stockTitle, active: false, isActive: active)
                    let filled = glyph(of: source, title: stockTitle, active: true, isActive: active)
                    item.image = normal ?? filled
                    item.selectedImage = filled ?? normal
                }
                return item
            }
            UIView.performWithoutAnimation {
                bar.setItems(newItems, animated: false)
                bar.setNeedsLayout()
                bar.layoutIfNeeded()
            }
        }

        var missing = false
        let items = bar.items ?? []
        for ((item, entry), active) in zip(zip(items, sources), activeFlags) {
            let shownTitle = options.hideLabels ? nil : name(entry)
            if shownTitle != item.title { item.title = shownTitle }
            switch entry {
            case .custom(let tab):
                if item.image == nil {
                    item.image = tab.outlineImage
                    item.selectedImage = tab.image
                }
            case .stock(let source):
                let stockTitle = title(source)
                let normal = glyph(of: source, title: stockTitle, active: false, isActive: active)
                let filled = glyph(of: source, title: stockTitle, active: true, isActive: active)
                if let image = normal ?? filled, item.image !== image { item.image = image }
                if let image = filled ?? normal, item.selectedImage !== image { item.selectedImage = image }
            }
            missing = missing || item.image == nil
        }
        let custom = CustomTabs.selectedKey.flatMap { key in sources.firstIndex { if case .custom(let tab) = $0 { return tab.key == key } else { return false } } }
        let active = custom ?? activeFlags.firstIndex(of: true)
        if let active, active < items.count, bar.selectedItem !== items[active] { bar.selectedItem = items[active] }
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
                    GlassNowPlayingBar.restyleForDockTransition()
                    GlassDockCollapse.updateOverlayLayout(in: win)
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.28) { [weak stock] in
                    guard let stock, let win = stock.window else { return }
                    _ = currentPlatterRect(in: win)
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
                if !GlassDockCollapse.isCollapsed { cachedExpandedPlatterWinRect = rect }
                return rect
            }
        }

        if let nativePlatter = findNativePlatter(in: window) {
            let rect = nativePlatter.convert(nativePlatter.bounds, to: window)
            if rect.width >= 100, rect.height >= 36 {
                if !GlassDockCollapse.isCollapsed { cachedExpandedPlatterWinRect = rect }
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
        return window.eeveeFirst(UITabBar.self) { bar in
            guard (!bar.isHidden || GlassDockCollapse.isCollapsed), bar.bounds.width >= 120, bar.bounds.height >= 36 else { return false }
            let rect = bar.convert(bar.bounds, to: window)
            return rect.midY >= window.bounds.height * 0.55 && rect.minY < window.bounds.height - 12
        }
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
                    bar.selectedItem = items[idx]
                    bar.tabBar(bar, didSelect: items[idx])
                } else if case .stock(let source) = bar.sources[idx] {
                    CustomTabs.deselect()
                    _ = EeveeFireTap(source)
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
                GlassNowPlayingBar.restyleIfNeeded()
                if let win = stock.window {
                    syncAllScrollViewBottomEdges(in: win)
                    GlassDockCollapse.updateOverlayLayout(in: win)
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.75) {
                applyGlassStyle(bar)
                applyBottomBackstopVisibility(for: stock)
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
        bar.setItems(fresh, animated: false)
        if let selected, selected < fresh.count { bar.selectedItem = fresh[selected] }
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
        guard !isApplyingGlassStyle else { return }
        isApplyingGlassStyle = true
        defer { isApplyingGlassStyle = false }

        let clear = options.useClearGlass
        let platterNode = platter(in: bar)

        var queue: [UIView] = bar.subviews
        var idx = 0
        var diag: [String] = []

        while idx < queue.count {
            let view = queue[idx]
            idx += 1
            queue += view.subviews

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
            objc_setAssociatedObject(scrollView, &appliedEdgeStateKey, NSNumber(value: true), .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        } else {
            if let saved = objc_getAssociatedObject(scrollView, &origEdgeHiddenKey) as? NSNumber {
                scrollView.bottomEdgeEffect.isHidden = saved.boolValue
                objc_setAssociatedObject(scrollView, &origEdgeHiddenKey, nil, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
            }
            objc_setAssociatedObject(scrollView, &appliedEdgeStateKey, NSNumber(value: false), .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        }
    }

    static func syncAllScrollViewBottomEdges(in window: UIWindow) {
        var queue: [UIView] = [window]
        var idx = 0
        while idx < queue.count {
            let v = queue[idx]
            idx += 1
            if let sv = v as? UIScrollView {
                syncScrollViewBottomEdge(sv)
            }
            queue += v.subviews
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

    private static func applyLaunchTab(_ tabs: [UIView], title: (UIView) -> String?, label: (UIView) -> UILabel?) {
        guard !launchTabApplied, tabs.allSatisfy({ !(title($0) ?? "").isEmpty }) else { return }
        launchTabApplied = true
        guard let wanted = options.launchTab,
              let tab = tabs.first(where: { title($0) == wanted }),
              !isActive(tab, label: label(tab)) else { return }
        let fired = EeveeFireTap(tab)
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
    }

    private static let minimumBarHeight: CGFloat = 62
    private static let ios26PlatterTargetHeight: CGFloat = 62

    static func computeBarFrame(
        stockBounds: CGRect,
        stockMaxYInWindow: CGFloat,
        windowHeight: CGFloat,
        windowSafeAreaBottom: CGFloat,
        cachedFullHeight: CGFloat?
    ) -> BarFrameLayout {
        guard stockBounds.height > 0 else {
            return BarFrameLayout(frame: stockBounds, extraTopHeight: 0, bottomSink: 0)
        }
        let requiredHeight: CGFloat
        if let full = cachedFullHeight, full >= minimumBarHeight {
            requiredHeight = full
        } else if windowSafeAreaBottom > 12 {
            requiredHeight = max(minimumBarHeight, 49 + windowSafeAreaBottom)
        } else {
            requiredHeight = minimumBarHeight
        }

        guard stockBounds.height < requiredHeight - 0.5 else {
            return BarFrameLayout(frame: stockBounds, extraTopHeight: 0, bottomSink: 0)
        }

        let bannerGapBelow = (windowHeight > 0 && stockMaxYInWindow > 0)
            ? max(0, windowHeight - stockMaxYInWindow)
            : 0
        let internalBottomPadding = max(0, requiredHeight - ios26PlatterTargetHeight)
        let sink: CGFloat
        if bannerGapBelow >= 8 && internalBottomPadding > 0 {
            sink = min(internalBottomPadding * 0.72, max(0, bannerGapBelow - 10))
        } else {
            sink = 0
        }

        let frame = CGRect(
            x: stockBounds.minX,
            y: stockBounds.maxY + sink - requiredHeight,
            width: stockBounds.width,
            height: requiredHeight
        )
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
        if winH > 0, stockMaxYInWin >= winH - 6, bounds.height >= minimumBarHeight {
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

    // How much taller the glass bar had to grow upward past Spotify's current strip, so the now-playing
    // bar moves up by the exact same amount and keeps its usual gap above the tab bar.
    static var extraHeight: CGFloat {
        guard let stock else { return 0 }
        return barFrameLayout(in: stock).extraTopHeight
    }

    private static func barFrame(in stock: UIView) -> CGRect {
        barFrameLayout(in: stock).frame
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
        item.eeveeFirst(UILabel.self) { !($0.text ?? "").isEmpty }
    }

    private static func iconView(in item: UIView, requireLayout: Bool = true) -> UIView? {
        item.eeveeFirst(UIView.self) {
            NSStringFromClass(type(of: $0)) == "SPTEncoreIconView" && (!requireLayout || $0.bounds.width >= 2)
        }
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
            guard let stock = GlassTabBar.stock else { return }
            GlassTabBar.meter.measure { GlassTabBar.sync(stock) }
            if let window = stock.window {
                GlassTabBar.syncAllScrollViewBottomEdges(in: window)
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            guard let stock = GlassTabBar.stock, let window = stock.window else { return }
            GlassTabBar.applyBottomBackstopVisibility(for: stock)
            GlassTabBar.syncAllScrollViewBottomEdges(in: window)
        }
    }
}

struct CustomTabsGroup: HookGroup {}

enum CustomTabs {
    static weak var dispatcher: NSObject?
    fileprivate(set) static var available = false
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

    // The page is pushed on the current Spotify tab, so the custom tab stays selected only while that page is on screen.
    private static func select(_ tab: CustomTab) {
        selectedKey = tab.key
        page = nil
        watch?.invalidate()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) {
            guard selectedKey == tab.key else { return }
            watch?.invalidate()
            watch = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { _ in
                guard let current = page else {
                    page = topController()
                    return
                }
                guard current.view.window == nil else { return }
                deselect()
            }
            watch?.fire()
        }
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

    func setMainUILoaded(_ loaded: Bool) {
        orig.setMainUILoaded(loaded)
        CustomTabs.capture(target, "setMainUILoaded")
    }

    func navigateToURI(_ uri: NSURL, options: Int64, interactionID: AnyObject?) {
        CustomTabs.capture(target, "navigation")
        orig.navigateToURI(uri, options: options, interactionID: interactionID)
    }

    func navigateToURI(_ uri: NSURL, options: Int64, reason: AnyObject?, completionHandler: AnyObject?, resultHandler: AnyObject?) {
        CustomTabs.capture(target, "navigation")
        orig.navigateToURI(uri, options: options, reason: reason, completionHandler: completionHandler, resultHandler: resultHandler)
    }
}

func activateGlassCustomTabs() {
    guard !CustomTabs.available else { return }
    let glass = LiquidGlass.launchOptions
    let count = UserDefaults.tabBarOptions.customTabs.count
    guard glass.enabled, glass.tabBar, count > 0 else { return }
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
