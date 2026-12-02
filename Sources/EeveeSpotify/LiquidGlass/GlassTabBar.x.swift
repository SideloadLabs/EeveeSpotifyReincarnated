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

    // The create item is an action, not a page, and this bar cannot drive
    // it: its state manager is reachable only through Spotify's own Swift
    // dispatch (see CreateMenuStateManagerHook). Where the GLASS item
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
        let glassHit = super.hitTest(point, with: event)
        guard let stock else { return glassHit }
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
                    let source = sources[index]
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
                        guard let self, let stock = self.stock else { return }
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
        // layout UITabBar's fill positioning produces.
        guard bounds.width > 0, !sources.isEmpty else { return nil }
        Self.gateResolution = "geometry"
        let count = CGFloat(sources.count)
        let index = Int(point.x / (bounds.width / count))
        return min(max(index, 0), sources.count - 1)
    }

    func tabBar(_ tabBar: UITabBar, didSelect item: UITabBarItem) {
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
    // The create menu's state manager, captured by CreateMenuStateManagerHook
    // if Spotify ever calls its methods through ObjC. In 9.2.4 those call
    // sites are Swift-internal, so the capture does not fire and the menu
    // is driven by handing the touch to the stock item instead (see
    // GlassSystemTabBar.hitTest). The capture and the IMP drive below stay
    // for builds where the methods are ObjC-called.
    static weak var createMenuManager: AnyObject?

    static func noteCreateMenuManager(_ manager: AnyObject) {
        if createMenuManager !== manager { createMenuManager = manager }
    }
    // The create item's own button view, assigned to the state manager by
    // Spotify's setup (CreateMenuStateManagerHook): whichever stock item
    // contains this view is the action item, in either item realization.
    static weak var createButtonView: UIView?

    static func noteCreateButtonView(_ view: UIView?) {
        if createButtonView !== view { createButtonView = view }
    }
    private static var createDriveAttempts = 0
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
    private static var filmKey: UInt8 = 0
    private static var platterLogged = false
    private static let tintObserver = NotificationCenter.default.addObserver(
        forName: .eeveeAlbumColorChanged, object: nil, queue: .main
    ) { _ in
        if let stock, let bar = objc_getAssociatedObject(stock, &barKey) as? GlassSystemTabBar { applyTint(bar) }
    }
    private static var options = UserDefaults.tabBarOptions
    private static var appliedOptions: TabBarOptions?
    private static let observer = NotificationCenter.default.addObserver(
        forName: .eeveeTabBarOptionsChanged, object: nil, queue: .main
    ) { _ in
        options = UserDefaults.tabBarOptions
        // Launch skips the hook when no custom tab is saved yet, so the first add has to arm it before the bar syncs.
        activateGlassCustomTabs()
        if let stock { sync(stock) }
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
           let bar = objc_getAssociatedObject(stock, &barKey) as? GlassSystemTabBar, !bar.isHidden {
            revealedWhileInactive = false
            rebuild(bar)
            eeveeLog("[EeveeSpotify][Glass] Tab bar rebuilt after activation")
        }
        sync(stock)
    }

    static func sync(_ stock: UIView) {
        _ = observer
        _ = tintObserver
        _ = activationObserver
        self.stock = stock
        let bar = systemBar(on: stock)
        guard let row = tabRow(in: stock) else {
            waitForTabs(stock)
            return
        }
        row.superview?.layoutIfNeeded()

        let tabs = row.arrangedSubviews.filter { !$0.isHidden && $0.bounds.width >= 20 }
        guard !tabs.isEmpty else {
            waitForTabs(stock)
            return
        }
        waitRetries = 0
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
        if sources != bar.sources || appliedOptions != options {
            bar.sources = sources
            appliedOptions = options
            bar.setItems(sources.enumerated().map {
                UITabBarItem(title: options.hideLabels ? nil : name($0.element), image: nil, tag: $0.offset)
            }, animated: false)
        }

        var missing = false
        let items = bar.items ?? []
        let activeFlags = sources.map { source -> Bool in
            guard case .stock(let tab) = source else { return false }
            return isActive(tab, label: labelOf(tab))
        }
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
        let active = custom ?? displayIndex(sources: sources, tabs: tabs, stock: stock, activeFlags: activeFlags)
        if let active, active < items.count, bar.selectedItem !== items[active] {
            bar.selectedItem = items[active]
            if custom == nil, active != activeFlags.firstIndex(of: true), displayLogOrdinal != active {
                displayLogOrdinal = active
                eeveeLog(
                    "[EeveeSpotify][Glass] Tab display follows the actual selection: index %d (appearance index %@)",
                    active, activeFlags.firstIndex(of: true).map { String($0) } ?? "-"
                )
            }
        }
        if missing && retries < 40 {
            retries += 1
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { sync(stock) }
        }

        reveal(bar, over: stock, ready: !missing || retries >= 40)
        applyLaunchTab(tabs, title: title, label: labelOf)
        applyTint(bar)

        let frame = barFrame(in: stock)
        if bar.frame != frame { bar.frame = frame }
        if stock.subviews.last !== bar { stock.bringSubviewToFront(bar) }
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
    private static func displayIndex(sources: [GlassTabSource], tabs: [UIView], stock: UIView, activeFlags: [Bool]) -> Int? {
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
    // nil. The state manager's isCreateMenuOpen is the same state the stock
    // bar's observers use to mark the item open (see triggerCreateMenu);
    // the item itself is found by the create-specific signals, independent
    // of the full action-item identification.
    private static func openCreateMenuOrdinal(in stockViews: [UIView]) -> Int? {
        let managerSaysOpen = createMenuManager.flatMap { createMenuIsOpen($0) } == true
        for (ordinal, view) in stockViews.enumerated() {
            let hasCreateItemView = view.eeveeFirst(UIView.self) {
                NSStringFromClass(type(of: $0)).hasSuffix("CreateMenuTabBarItemView")
            } != nil
            let isCreateItem: Bool
            if let button = createButtonView, button === view || button.isDescendant(of: view) {
                isCreateItem = true
            } else if hasCreateItemView {
                isCreateItem = true
            } else if let identity = itemIdentity(view), UserDefaults.knownCreateTabIdentities.contains(identity) {
                isCreateItem = true
            } else {
                isCreateItem = false
            }
            guard isCreateItem else { continue }
            // The menu's open state, read from the item itself: the state
            // manager is unreachable (see createMenuManager), but the item
            // view keeps its own isCurrentlyOpen — the very flag Spotify's
            // rendering of this item follows — updated by the selection
            // controller as the menu opens and closes. The manager's word
            // is still honored where a capture exists.
            if managerSaysOpen || createItemIsOpen(view) { return ordinal }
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

    // Spotify's own bar stays up until ours has every icon, so launch never shows an empty glass bar.
    private static func reveal(_ bar: GlassSystemTabBar, over stock: UIView, ready: Bool) {
        guard ready else { return }
        if bar.isHidden {
            for sub in stock.subviews where sub !== bar && sub.alpha != 0 {
                sub.alpha = 0
                sub.isUserInteractionEnabled = false
            }
            bar.alpha = 0
            bar.isHidden = false
            rebuild(bar)
            UIView.animate(withDuration: 0.2) { bar.alpha = 1 }
            eeveeLog("[EeveeSpotify][Glass] Tab bar revealed after %d retries", retries)
        }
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
    // pass is guaranteed. Poll briefly while the glass bar is still hidden; once it is revealed the
    // normal layout/tap/foreground paths keep it in sync.
    private static func waitForTabs(_ stock: UIView) {
        guard !waitScheduled, waitRetries < 60,
              let bar = objc_getAssociatedObject(stock, &barKey) as? GlassSystemTabBar, bar.isHidden else { return }
        waitScheduled = true
        waitRetries += 1
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak stock] in
            waitScheduled = false
            guard let stock else { return }
            sync(stock)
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
            $0 !== bar && NSStringFromClass(type(of: $0)).hasSuffix("PlatterView") && $0.bounds.width > 100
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
    // selects nothing; it drives the create menu's state manager instead
    // (see triggerCreateMenu).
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
                        return true
                    case .actionItem:
                        return triggerCreateMenu(ordinal: ordinal)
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
    // - the item contains the create button view Spotify's setup assigned
    //   to the create menu's state manager, which is realization-independent;
    // - the item's "TabBar.Item.*" identity was learned from one of the
    //   signals above on an earlier bar (see actionOrdinals(in:)), so the
    //   identity alone re-identifies it when a later bar's subtrees are
    //   realized differently.
    // Page tabs use the tab bar's element view instead; the create item's
    // view is a passive display view whose open state the menu's state
    // manager drives, with no page behind it.
    static func isActionItem(_ view: UIView) -> Bool {
        let hasCreateItemView = view.eeveeFirst(UIView.self) {
            NSStringFromClass(type(of: $0)).hasSuffix("CreateMenuTabBarItemView")
        } != nil
        if hasCreateItemView { return true }
        if let button = createButtonView, button === view || button.isDescendant(of: view) { return true }
        if let identity = itemIdentity(view),
           UserDefaults.knownCreateTabIdentities.contains(identity) { return true }
        return false
    }

    // The ordinals of the action items among the stock views, learned as a
    // side effect: the identity of every action item identified by the
    // class or button signal is remembered (persisted next to the known tab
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

    // Drives the create menu for a tap on the create item. The item has no
    // page, so there is nothing to select; in the stock bar its tap ends at
    // the create menu's state manager (CreateMenuStateManagerImpl), whose
    // setCreateMenuOpen(isOpen:) is the single mutation point for the menu's
    // open state — it stores the flag and notifies the observers that present
    // and dismiss the menu UI and mark the item open. Toggling that entry,
    // as a tap on the item toggles the menu, is the equivalent of the stock
    // tap. The stock caller reaches it through Swift protocol-witness
    // dispatch (there are no ObjC call sites), so the instance cannot be
    // looked up from the bar; CreateMenuStateManagerHook captures it during
    // feature setup instead.
    // The state manager is a Swift-native class: it is registered with
    // the ObjC runtime and its methods are @objc, but it does not derive
    // from NSObject, so it offers no KVC and no NSObject methods. Its
    // state is read and driven through the runtime's method tables
    // instead — the same entry points its own callers use.
    private static func createMenuIsOpen(_ manager: AnyObject) -> Bool? {
        let selector = NSSelectorFromString("isCreateMenuOpen")
        guard let cls = object_getClass(manager),
              let method = class_getInstanceMethod(cls, selector) else { return nil }
        typealias IsOpen = @convention(c) (AnyObject, Selector) -> Bool
        return unsafeBitCast(method_getImplementation(method), to: IsOpen.self)(manager, selector)
    }

    private static func triggerCreateMenu(ordinal: Int) -> Bool {
        guard let manager = createMenuManager else {
            // Capture runs during create-feature setup, which normally
            // precedes any tap on the item; if a tap lands first, retry the
            // drive briefly instead of dropping the tap outright. The tap
            // reports success while a retry is pending; the eventual drive
            // (or its failure) logs its own line.
            if createDriveAttempts < 4 {
                createDriveAttempts += 1
                eeveeLog("[EeveeSpotify][Glass] selectStockTab: ordinal %d is the create item; state manager not captured yet, retry %d scheduled", ordinal, createDriveAttempts)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                    _ = triggerCreateMenu(ordinal: ordinal)
                }
                return true
            }
            eeveeLog("[EeveeSpotify][Glass] selectStockTab: ordinal %d is the create item but no create menu state manager captured yet", ordinal)
            return false
        }
        createDriveAttempts = 0
        let selector = NSSelectorFromString("setCreateMenuOpenWithIsOpen:")
        guard let cls = object_getClass(manager),
              let method = class_getInstanceMethod(cls, selector),
              let isOpen = createMenuIsOpen(manager) else {
            eeveeLog("[EeveeSpotify][Glass] selectStockTab: captured create menu state manager lacks the expected methods")
            return false
        }
        typealias SetCreateMenuOpen = @convention(c) (AnyObject, Selector, Bool) -> Void
        unsafeBitCast(method_getImplementation(method), to: SetCreateMenuOpen.self)(manager, selector, !isOpen)
        eeveeLog("[EeveeSpotify][Glass] selectStockTab: ordinal %d create item; menu %@ via state manager", ordinal, isOpen ? "closed" : "opened")
        return true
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

    // Spotify lays its iPad tab bar out as a short full-width strip, well under the height a tab bar
    // needs for an icon plus a label. Inheriting that height squashes the items, so the glass bar gets
    // a floor of its own and is centred on Spotify's strip to keep the row where it was.
    // A bare 49pt strip is not enough on iOS 26: the glass platter is 62pt and squeezes its
    // labels into whatever height it is given. Grow upward instead of centring so banners that
    // shrink the strip (offline/data-saver) cannot cover the labels.
    private static let minimumBarHeight: CGFloat = 62

    // How much taller the glass bar had to grow than Spotify's current strip, so the now-playing
    // bar can move up by the same amount and keep its usual gap above the tab bar.
    static var extraHeight: CGFloat {
        guard let stock else { return 0 }
        let bounds = stock.bounds
        guard bounds.height > 0, bounds.height < minimumBarHeight else { return 0 }
        return minimumBarHeight - bounds.height
    }

    private static func barFrame(in stock: UIView) -> CGRect {
        let bounds = stock.bounds
        guard bounds.height > 0, bounds.height < minimumBarHeight else { return bounds }
        return CGRect(x: bounds.minX, y: bounds.maxY - minimumBarHeight,
                      width: bounds.width, height: minimumBarHeight)
    }

    private static func systemBar(on stock: UIView) -> GlassSystemTabBar {
        if let bar = objc_getAssociatedObject(stock, &barKey) as? GlassSystemTabBar { return bar }
        let bar = GlassSystemTabBar(frame: barFrame(in: stock))
        bar.isHidden = true
        bar.overrideUserInterfaceStyle = .dark
        bar.tintColor = UIColor(red: 0.12, green: 0.84, blue: 0.38, alpha: 1)
        bar.delegate = bar
        bar.stock = stock
        // The bar is a touch taller than Spotify's strip on iPad, so it must not be clipped away.
        stock.clipsToBounds = false
        retries = 0
        waitRetries = 0
        waitScheduled = false
        revealedWhileInactive = false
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
        item.eeveeFirst(UILabel.self) { !($0.text ?? "").isEmpty }
    }

    private static func iconView(in item: UIView) -> UIView? {
        item.eeveeFirst(UIView.self) { NSStringFromClass(type(of: $0)) == "SPTEncoreIconView" && $0.bounds.width >= 2 }
    }

    private static func iconIsActive(_ item: UIView) -> Bool? {
        guard let icon = iconView(in: item), icon.responds(to: NSSelectorFromString("isActive")) else { return nil }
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
        if let image = iconView(in: item).flatMap({ EeveeEncoreIconImage($0, active) ?? (isActive == active ? EeveeRenderTemplate($0) : nil) }) {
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
}

class GlassTabBarContainerHook: ClassHook<UIViewController> {
    typealias Group = GlassTabBarGroup
    static let targetName = "_TtC23NavigationUI_TabBarImpl19TabBarContainerImpl"

    func setSelectedViewController(_ controller: UIViewController) {
        orig.setSelectedViewController(controller)
        guard #available(iOS 26.0, *) else { return }
        DispatchQueue.main.async {
            CustomTabs.recheckSelection()
            guard let stock = GlassTabBar.stock else { return }
            GlassTabBar.meter.measure { GlassTabBar.sync(stock) }
        }
    }
}

// Captures the create menu's state manager so a glass tap on the create item
// can drive the same state entry the stock tap ends at (see
// GlassTabBar.triggerCreateMenu). The manager is a DI-owned service; its
// observer registration, button-view assignment and state changes all run
// during create-feature setup, before a glass tap on the item can happen.
// The hooks only record the instance and call through unchanged.
// AnyObject, not NSObject: CreateMenuStateManagerImpl is a Swift-native
// class that does not derive from NSObject, and Orion computes the target
// by casting the looked-up class to the declared type — an NSObject
// declaration can never match it, so the hook failed activation with
// targetHasIncompatibleType and the manager was never captured.
class CreateMenuStateManagerHook: ClassHook<AnyObject> {
    typealias Group = GlassTabBarGroup
    static let targetName = "_TtC23CreateMenu_PlatformImpl26CreateMenuStateManagerImpl"

    func setCreateMenuOpenWithIsOpen(_ isOpen: Bool) {
        orig.setCreateMenuOpenWithIsOpen(isOpen)
        guard #available(iOS 26.0, *) else { return }
        GlassTabBar.noteCreateMenuManager(target)
        // The glass bar marks the create item selected while the menu is
        // open and restores the page tab when it closes (see
        // GlassTabBar.displayIndex), whoever drove the state change.
        DispatchQueue.main.async {
            guard let stock = GlassTabBar.stock else { return }
            GlassTabBar.meter.measure { GlassTabBar.sync(stock) }
        }
    }

    func addObserverWithObserver(_ observer: AnyObject) {
        orig.addObserverWithObserver(observer)
        guard #available(iOS 26.0, *) else { return }
        GlassTabBar.noteCreateMenuManager(target)
    }

    func setCreateButtonView(_ view: UIView?) {
        orig.setCreateButtonView(view)
        guard #available(iOS 26.0, *) else { return }
        GlassTabBar.noteCreateMenuManager(target)
        GlassTabBar.noteCreateButtonView(view)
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
