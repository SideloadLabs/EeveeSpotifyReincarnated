import Foundation

private func require(_ condition: @autoclosure () -> Bool, _ message: String) {
    guard condition() else { fatalError("FAIL: \(message)") }
}

private func repoRootURL() -> URL {
    var directory = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
    while true {
        let candidate = directory.appendingPathComponent("Sources/EeveeSpotify/LiquidGlass")
        if FileManager.default.fileExists(atPath: candidate.path) {
            return directory
        }
        let parent = directory.deletingLastPathComponent()
        if parent.path == directory.path { break }
        directory = parent
    }
    fatalError("FAIL: could not locate Sources/EeveeSpotify/LiquidGlass")
}

private func readSource(_ relativePath: String) -> String {
    let url = repoRootURL().appendingPathComponent(relativePath)
    guard let text = try? String(contentsOf: url, encoding: .utf8) else {
        fatalError("FAIL: could not read \(relativePath)")
    }
    return text
}

private func checkWidthSyncWiring() {
    let npb = readSource("Sources/EeveeSpotify/LiquidGlass/GlassNowPlayingBar.x.swift")
    let tabBar = readSource("Sources/EeveeSpotify/LiquidGlass/GlassTabBar.x.swift")

    require(tabBar.contains("static func currentPlatterRect(in window: UIWindow) -> CGRect?"),
            "GlassTabBar must expose currentPlatterRect(in:) for NowPlayingBar width alignment")
    require(tabBar.contains("GlassNowPlayingBar.restyleIfNeeded()"),
            "GlassTabBar must trigger NowPlayingBar restyle when platter geometry updates")
    require(npb.contains("GlassTabBar.currentPlatterRect(in: window)"),
            "GlassNowPlayingBar must align against GlassTabBar's platter geometry")
    require(npb.contains("alignCardHorizontally(card, in: host, targetMinX: tMinX, targetWidth: tWidth)"),
            "GlassNowPlayingBar must align the card's horizontal insets to match the tab bar")
    require(npb.contains("isAdjustingLayout"),
            "GlassNowPlayingBar horizontal alignment must guard against recursive layout passes")
    require(npb.contains("updateConnectButtonVisibility(in: card, collapsed: useCollapsedInline)"),
            "GlassNowPlayingBar must hide Connect button while collapsed inline and respect user setting on expand")
}

private func checkDockCollapseWiring() {
    let liquid = readSource("Sources/EeveeSpotify/LiquidGlass/LiquidGlass.x.swift")
    let collapse = readSource("Sources/EeveeSpotify/LiquidGlass/GlassDockCollapse.x.swift")
    let tabBar = readSource("Sources/EeveeSpotify/LiquidGlass/GlassTabBar.x.swift")
    let transition = readSource("Sources/EeveeSpotify/LiquidGlass/GlassTransition.x.swift")
    let options = readSource("Sources/EeveeSpotify/LiquidGlass/LiquidGlassOptions.swift")

    require(liquid.contains("activate(GlassDockCollapseGroup(), GlassDockScrollHook.targetName)"),
            "activateLiquidGlass must activate GlassDockCollapseGroup when tabBar or nowPlaying is enabled")
    require(collapse.contains("class GlassDockScrollHook: ClassHook<UIScrollView>"),
            "GlassDockCollapse must hook UIScrollView scroll events")
    require(collapse.contains("win.bounds.width < 520"),
            "GlassDockCollapse must restrict scroll collapse to compact screen widths")
    require(collapse.contains("GlassNowPlayingBar.activeHost") && collapse.contains("hitTest(ptNP, with: event)"),
            "Collapsed dock overlay must forward center touches to the lowered NowPlayingBar")
    require(collapse.contains("GlassTabBar.triggerTab(search: false)") && collapse.contains("GlassTabBar.triggerTab(search: true)"),
            "Collapsed dock circle buttons must trigger Home and Search tabs")
    require(tabBar.contains("GlassDockCollapse.ensureOverlayOnTop(in: stock)"),
            "GlassTabBar.sync must keep the collapsed overlay above the hidden tab bar")
    require(tabBar.contains("GlassDockCollapse.setCollapsed(false, animated: true)"),
            "Tab selection or disabling scroll collapse must expand the dock back")
    require(transition.contains("GlassDockCollapse.setCollapsed(false, animated: false)"),
            "Full-screen player transitions must expand a collapsed dock before snapshotting")
    require(options.contains("var scrollCollapse: Bool?") && options.contains("scrollCollapse != false"),
            "TabBarOptions.collapseOnScroll must default to enabled and remain Codable-compatible")
}

private func checkClearGlassDockWiring() {
    let options = readSource("Sources/EeveeSpotify/LiquidGlass/LiquidGlassOptions.swift")
    let settings = readSource("Sources/EeveeSpotify/LiquidGlass/TabBarSettingsView.swift")
    let kit = readSource("Sources/EeveeSpotify/LiquidGlass/GlassKit.swift")
    let tabBar = readSource("Sources/EeveeSpotify/LiquidGlass/GlassTabBar.x.swift")
    let npb = readSource("Sources/EeveeSpotify/LiquidGlass/GlassNowPlayingBar.x.swift")
    let collapse = readSource("Sources/EeveeSpotify/LiquidGlass/GlassDockCollapse.x.swift")
    let zhCN = readSource("layout/Library/Application Support/EeveeSpotify.bundle/zh-CN.lproj/Localizable.strings")

    require(options.contains("var clearGlass: Bool?") && options.contains("var useClearGlass: Bool"),
            "TabBarOptions must persist optional clearGlass defaulting to false")
    require(settings.contains("tab_bar_clear_glass") && settings.contains("tabs.useClearGlass"),
            "TabBarSettingsView must expose Clear Glass Dock toggle")
    require(zhCN.contains("tab_bar_clear_glass = \"通透玻璃底栏\";"),
            "zh-CN localization must define tab_bar_clear_glass")
    require(kit.contains("style: UIGlassEffect.Style = .regular") && kit.contains("styleKey"),
            "GlassKit must track and switch UIGlassEffect.Style dynamically")
    require(tabBar.contains("applyGlassStyle(bar)") && tabBar.contains("UIGlassEffect(style: .clear)") && tabBar.contains("bottomEdgeEffect.isHidden"),
            "GlassTabBar must switch capsule glass style to .clear and toggle bottomEdgeEffect")
    require(tabBar.contains("GlassNowPlayingBar.restyleForDockTransition()"),
            "Toggling tab bar options must live-refresh NowPlayingBar glass style")
    require(npb.contains("UserDefaults.tabBarOptions.useClearGlass ? .clear : .regular"),
            "GlassNowPlayingBar must follow Clear Glass Dock setting")
    require(collapse.contains("clearGlass ? .clear : .regular") && collapse.contains("GlassTabBar.syncScrollViewBottomEdge(target)"),
            "GlassDockCollapse must apply clear glass to circle buttons and sync scroll view bottom edge effect")
}

private func checkProgressBarAndFewTabsCollapseWiring() {
    let options = readSource("Sources/EeveeSpotify/LiquidGlass/LiquidGlassOptions.swift")
    let npbSettings = readSource("Sources/EeveeSpotify/LiquidGlass/NowPlayingBarSettingsView.swift")
    let npb = readSource("Sources/EeveeSpotify/LiquidGlass/GlassNowPlayingBar.x.swift")
    let tabBar = readSource("Sources/EeveeSpotify/LiquidGlass/GlassTabBar.x.swift")
    let collapse = readSource("Sources/EeveeSpotify/LiquidGlass/GlassDockCollapse.x.swift")
    let zhCN = readSource("layout/Library/Application Support/EeveeSpotify.bundle/zh-CN.lproj/Localizable.strings")

    require(options.contains("var hideProgressBar: Bool?") && options.contains("var hidesProgressBar: Bool")
            && options.contains("hideProgressBar != false"),
            "NowPlayingBarOptions must expose backward-compatible hidesProgressBar defaulting to true")
    require(npbSettings.contains("npb_hide_progress_bar") && npbSettings.contains("npb_glass_style_footer")
            && npbSettings.contains("options.hidesProgressBar"),
            "NowPlayingBarSettingsView must expose Hide progress bar toggle and Liquid Glass style footer")
    require(zhCN.contains("npb_hide_progress_bar = \"隐藏播放进度条\";")
            && zhCN.contains("npb_glass_style_footer = \"以上样式仅在开启 Liquid Glass 时生效。\";"),
            "zh-CN localization must define npb_hide_progress_bar and npb_glass_style_footer")
    require(npb.contains("updateProgressBarVisibility(in: card, show: !options.hidesProgressBar)")
            && npb.contains("isMiniPlayerProgressView"),
            "GlassNowPlayingBar must toggle mini player progress bar visibility live")
    require(collapse.contains("static func collapsedSpan(in window: UIWindow, platterWin: CGRect?)")
            && npb.contains("GlassDockCollapse.collapsedSpan(in: window, platterWin: platterWin)"),
            "Collapsed dock must use full comfortable horizontal span even with 2-3 tabs to avoid overlap")
    require(collapse.contains("tabBar.isHidden = true") && tabBar.contains("var hasRevealed = false")
            && tabBar.contains("if !bar.hasRevealed"),
            "Collapsed dock must physically hide the tab bar without triggering cold-launch re-reveal")
}

checkWidthSyncWiring()
checkDockCollapseWiring()
checkClearGlassDockWiring()
checkProgressBarAndFewTabsCollapseWiring()
print("Glass dock collapse, width sync, clear glass dock, and progress bar regression tests passed")
