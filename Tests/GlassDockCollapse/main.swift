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
    require(collapse.contains("compactWidthLimit: CGFloat = 520")
            && collapse.contains("win.bounds.width < compactWidthLimit"),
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

private func checkAdaptiveLightDarkThemeWiring() {
    let header = readSource("Sources/EeveeSpotifyC/include/Tweak.h")
    let colorSwap = readSource("Sources/EeveeSpotifyC/ColorSwap.m")
    let adaptive = readSource("Sources/EeveeSpotifyC/AdaptiveTheme.m")
    let theme = readSource("Sources/EeveeSpotify/Pages/Theme.swift")
    let appearance = readSource("Sources/EeveeSpotify/LiquidGlass/AppearanceSettingsView.swift")
    let homeGrad = readSource("Sources/EeveeSpotify/Pages/HomeGradient.x.swift")
    let coverBackdrop = readSource("Sources/EeveeSpotify/LiquidGlass/CoverBackdrop.swift")
    let settingsVC = readSource("Sources/EeveeSpotify/Settings/ViewControllers/EeveeSettingsViewController.swift")
    let zhCN = readSource("layout/Library/Application Support/EeveeSpotify.bundle/zh-CN.lproj/Localizable.strings")

    require(header.contains("EeveeInstallAdaptiveTheme") && header.contains("EeveeSetAppearanceMode")
            && header.contains("EeveeIsLightThemeActive"),
            "Tweak.h must bridge adaptive theme functions to Swift")
    require(colorSwap.contains("sAmoled && !EeveeIsLightThemeActive()"),
            "ColorSwap AMOLED blacking must yield when Light theme is active")
    require(adaptive.contains("NSThread.isMainThread") && adaptive.contains("EeveeBG_")
            && adaptive.contains("isInsideHiddenStockTabBar")
            && adaptive.contains("gThemeGeneration")
            && adaptive.contains("ensureStatusBarStyleHookedForClass")
            && adaptive.contains("isInsideNowPlayingBar")
            && adaptive.contains("CAShapeLayer.class"),
            "AdaptiveTheme must stay main-thread safe, refresh off-screen VCs bidirectionally, hook status bar subclasses, adapt mini player text, and remap Encore CAShapeLayer cards")
    require(header.contains("EeveeApplyThemeToSubtree"),
            "Tweak.h must export EeveeApplyThemeToSubtree for live component subtree syncing")
    require(theme.contains("enum AppearanceMode") && theme.contains("return .system")
            && theme.contains("EeveeInstallAdaptiveTheme(mode.rawValue)"),
            "Theme.swift must default AppearanceMode to .system and activate adaptive theme on launch")
    require(appearance.contains("appearanceModeRow") && appearance.contains("Theme.applyAppearanceMode"),
            "AppearanceSettingsView must expose live AppearanceMode segmented picker")
    require(homeGrad.contains("!Theme.isLight") && homeGrad.contains(".eeveeAppearanceChanged"),
            "HomeGradient must pause dark wash in Light mode and react to appearance changes")
    require(coverBackdrop.contains("alwaysDark: Bool = false") && coverBackdrop.contains(".systemUltraThinMaterialLight"),
            "CoverBackdrop must adapt to Light mode on playlists/albums while keeping player dark")
    require(settingsVC.contains("Theme.targetInterfaceStyle") && settingsVC.contains(".eeveeAppearanceChanged"),
            "EeveeSettingsViewController must adapt live to Light/Dark appearance")
    require(zhCN.contains("appearance_mode = \"外观模式\";") && zhCN.contains("appearance_mode_system = \"跟随系统\";")
            && zhCN.contains("background_color_dark_only_footer = \"仅在深色模式下生效。\";"),
            "zh-CN localization must define appearance mode and dark-only background color strings")
    let bgColorView = readSource("Sources/EeveeSpotify/Pages/BackgroundColorView.swift")
    require(bgColorView.contains("background_color_dark_only_footer")
            && appearance.contains("background_color_section_footer"),
            "BackgroundColorView and AppearanceSettingsView must clarify dark-mode-only scope for background color")
}

private func checkBannerTabBarHeightProtectionWiring() {
    let tabBar = readSource("Sources/EeveeSpotify/LiquidGlass/GlassTabBar.x.swift")
    require(tabBar.contains("static func computeBarFrame(")
            && tabBar.contains("cachedFullBarHeight")
            && tabBar.contains("platterHeight: CGFloat = 62")
            && tabBar.contains("notchedSafeAreaThreshold: CGFloat = 12")
            && tabBar.contains("windowSafeAreaBottom > notchedSafeAreaThreshold")
            && tabBar.contains("override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView?")
            && tabBar.contains("func pointInside(_ point: CGPoint, withEvent event: UIEvent?) -> Bool")
            && tabBar.contains("GlassNowPlayingBar.restyleForDockTransition()")
            && tabBar.contains("static func computeStatusBannerPillFrame(")
            && tabBar.contains("static func styleStatusBannerBar(_ bannerBar: UIView)")
            && tabBar.contains("static func styleBottomStatusBanner(for stock: UIView)")
            && tabBar.contains("extendContentBehindStatusBanner")
            && tabBar.contains("restoreExtendedBannerContentIfNeeded")
            && tabBar.contains("LimitedExperienceIndicatorBar")
            && tabBar.contains("EeveeInstallStatusBannerHook"),
            "GlassTabBar must preserve full iOS 26 UITabBar height when offline/status banners shrink stock strip, allow hit-testing above stock bounds, hook and style LimitedExperienceIndicatorBar as a compact Liquid Glass pill without changing height while extending underlying content behind the transparent banner, and resync mini player immediately")
    let adaptive = readSource("Sources/EeveeSpotifyC/AdaptiveTheme.m")
    require(adaptive.contains("kOrigFontKey")
            && adaptive.contains("attributedStringHasExplicitFont")
            && adaptive.contains("mappedLightNowPlayingFont")
            && adaptive.contains("applyLightFontToNowPlayingLabel")
            && adaptive.contains("UIFontWeightSemibold")
            && adaptive.contains("UIFontWeightMedium")
            && adaptive.contains("isToolbarChipVisualEffectView")
            && adaptive.contains("createLightToolbarChipEffect")
            && adaptive.contains("restoreToolbarChipEffectOnView")
            && adaptive.contains("@selector(setEffect:)"),
            "AdaptiveTheme must boost Light-mode mini player title/artist font weights (Semibold/Medium) and adapt playlist ToolbarChip dark blur views to Light Liquid Glass / light material with lossless Dark-mode restoration")
}

private func checkMiniPlayerIconAndUnifiedGlassSheetsWiring() {
    let adaptive = readSource("Sources/EeveeSpotifyC/AdaptiveTheme.m")
    let npb = readSource("Sources/EeveeSpotify/LiquidGlass/GlassNowPlayingBar.x.swift")
    let speedPitch = readSource("Sources/EeveeSpotify/Player/SpeedPitchMenuView.swift")

    require(adaptive.contains("isSmallIconShapeLayer")
            && adaptive.contains("isHorizontalPill")
            && adaptive.contains("applyLightThemeToNestedNonViewLayers")
            && adaptive.contains("restoreNestedNonViewLayers")
            && adaptive.contains("applyLightThemeToShapeLayerAnimations")
            && adaptive.contains("kOrigShapeAnimsKey")
            && adaptive.contains("kOrigBtnCfgImageKey")
            && adaptive.contains("UIGraphicsPushContext(ctx)"),
            "AdaptiveTheme must not misclassify 44x44 icon buttons as pill backgrounds and must adapt deeply nested Lottie CAShapeLayers, keyframe color animations, and symbol/vector white icons")
    require(adaptive.contains("enclosingSheetContainer")
            && adaptive.contains("isFullScreenModalHost")
            && adaptive.contains("UIModalPresentationFullScreen")
            && adaptive.contains("sheetHostHasGlassBackdrop")
            && adaptive.contains("isSheetBackdropCanvas")
            && adaptive.contains("return UIColor.clearColor;")
            && !adaptive.contains("[UIColor colorWithWhite:0.98 alpha:0.68]")
            && adaptive.contains("strncmp(raw, \"_UI\", 3) == 0")
            && adaptive.contains("isSwiftUIDarkHardcodedSheetHost")
            && adaptive.contains("DevicePickerElementView")
            && adaptive.contains("createLightHuePreservingInvertFilter")
            && adaptive.contains("strstr(raw, \"DevicePicker\") != NULL")
            && adaptive.contains("strstr(raw, \"AddToPlaylist\") != NULL"),
            "AdaptiveTheme must clear dark full-width sheet canvases, never misclassify UIKit _UITextLayoutCanvasView as dark Canvas, and hue-preserving invert pure-SwiftUI DevicePicker sheets")
    require(npb.contains("lastLightSubtreeSync") && npb.contains("EeveeApplyThemeToSubtree(host)"),
            "GlassNowPlayingBar must resync light-mode icons on track/state updates even when card geometry is cached")
    require(speedPitch.contains("Theme.isLight ? UIColor(white: 0.06, alpha: 1) : .white")
            && speedPitch.contains("dark: !Theme.isLight"),
            "SpeedPitchMenuView embedded in context menu sheets must adapt its primary/secondary ink and prompt to Light mode")
    require(adaptive.contains("stockTabBarHasGlassOverlay")
            && adaptive.contains("isInsideVisibleStockTabBar")
            && adaptive.contains("mapLightTextToDarkForView")
            && adaptive.contains("mappedLightIconAnimation")
            && adaptive.contains("installStockTabBarInteractionHookIfNeeded")
            && adaptive.contains("isInsideGlassNowPlayingBar")
            && adaptive.contains("isStockNowPlayingBarOnDarkSurface")
            && adaptive.contains("isOverFullBleedMediaCard")
            && adaptive.contains("cellHasRotatedArtworkOrColoredCard")
            && adaptive.contains("CoverArtTilt")
            && adaptive.contains("isLightModalSheetVCNameCStr")
            && adaptive.contains("kOrigBtnCfgAttrTitleKey")
            && adaptive.contains("animationContainsUnmappedLightColor")
            && adaptive.contains("cgColorsNearlyEqual")
            && adaptive.contains("setDisableActions:YES")
            && adaptive.contains("installKeyboardAppearanceHooksOnClass")
            && adaptive.contains("UITextInputTraits")
            && adaptive.contains("kOrigKeyboardAppearanceKey")
            && adaptive.contains("UIKeyboardAppearanceDark")
            && adaptive.contains("installTextInputColorHooks")
            && adaptive.contains("applyLightTextAttributesOnTextField")
            && adaptive.contains("kOrigDefaultTextAttrsKey")
            && adaptive.contains("kLastObservedSystemStyleDefaultsKey")
            && adaptive.contains("prepareWindowBeforeDisplay")
            && adaptive.contains("@selector(makeKeyAndVisible)")
            && adaptive.contains("@selector(setRootViewController:)")
            && adaptive.contains("@selector(initWithWindowScene:)")
            && adaptive.contains("@selector(initWithFrame:)")
            && adaptive.contains("@selector(viewDidLoad)")
            && adaptive.contains("UISceneWillConnectNotification")
            && adaptive.contains("UIWindowLevelStatusBar")
            && adaptive.contains("kOrigWindowBgColorKey")
            && adaptive.contains("isTintedSurfaceColor")
            && adaptive.contains("isPreservedDarkSurfaceColor")
            && adaptive.contains("gradientLayerHasDarkOrTintedSurface")
            && adaptive.contains("sampleRenderedLayerContentsIsDarkOrTinted")
            && adaptive.contains("isInsideDarkOrColoredPromoCard")
            && adaptive.contains("schedulePromoCardSubtreeResync")
            && adaptive.contains("cellHasDarkOrColoredPromoSurface")
            && adaptive.contains("looksLikeStandaloneLightPageChip")
            && adaptive.contains("chipHostHasAccentFill")
            && adaptive.contains("isNeutralDarkFadeScrimGradient")
            && adaptive.contains("isGradientProtectedContext")
            && adaptive.contains("createTintedCGImage")
            && adaptive.contains("encoreIconEffectiveMappedDarkColor")
            && adaptive.contains("kOrigLayerContentsKey")
            && adaptive.contains("@selector(setContents:)"),
            "AdaptiveTheme must only skip stock TabBarView when GlassSystemTabBar is mounted, adapt visible stock tab bar selected/unselected contrast without flicker or white flash (including Swift-dispatched SPTEncoreIconView layer.contents), protect dark stock mini player cards when Liquid Glass is off, preserve full-bleed promotional media banners, rotated browse category cards across all sub-pages, full-screen artwork viewers presented from NPV, UIButtonConfiguration attributed titles, and Light-mode keyboard appearance")
}

private func checkColdLaunchZeroFlashWiring() {
    let header = readSource("Sources/EeveeSpotifyC/include/Tweak.h")
    let bridge = readSource("Sources/EeveeSpotifyC/EncoreBridge.m")
    let adaptive = readSource("Sources/EeveeSpotifyC/AdaptiveTheme.m")
    let liquid = readSource("Sources/EeveeSpotify/LiquidGlass/LiquidGlass.x.swift")
    let tabBar = readSource("Sources/EeveeSpotify/LiquidGlass/GlassTabBar.x.swift")
    let npb = readSource("Sources/EeveeSpotify/LiquidGlass/GlassNowPlayingBar.x.swift")

    require(header.contains("EeveeSetLiquidGlassTabBarActive")
            && header.contains("EeveeSetLiquidGlassNowPlayingBarActive")
            && header.contains("EeveeInstallTabBarLaunchHooks")
            && header.contains("EeveeInstallNowPlayingBarAppearHook"),
            "Tweak.h must export cold-launch Liquid Glass tab/now-playing bar hooks and active-state bridges")
    require(bridge.contains("EeveeInstallTabBarLaunchHooks")
            && bridge.contains("_TtC23NavigationUI_TabBarImpl17TabBarCompactView")
            && bridge.contains("EeveeInstallNowPlayingBarAppearHook"),
            "EncoreBridge must install early didMoveToWindow, didAddSubview, TabBarCompactView.layoutSubviews, and NowPlayingBar viewWillAppear hooks")
    require(adaptive.contains("gLiquidGlassTabBarActive")
            && adaptive.contains("gLiquidGlassNowPlayingBarActive")
            && adaptive.contains("EeveeSetLiquidGlassTabBarActive")
            && adaptive.contains("EeveeSetLiquidGlassNowPlayingBarActive"),
            "AdaptiveTheme must respect Liquid Glass active flags from frame 0 before overlay subviews mount")
    require(liquid.contains("EeveeSetLiquidGlassTabBarActive(true)")
            && liquid.contains("GlassTabBar.installEarlyLaunchHooks()")
            && liquid.contains("EeveeSetLiquidGlassNowPlayingBarActive(true)")
            && liquid.contains("GlassNowPlayingBar.installAppearHook()"),
            "activateLiquidGlass must wire frame-0 active flags and early launch hooks")
    require(tabBar.contains("suppressStockChrome(in: stock, bar: bar)")
            && tabBar.contains("prewarmIfPossible(bar, over: stock)")
            && tabBar.contains("restoreStockChromeOnFallback(in: stock, bar: bar)")
            && tabBar.contains("needsPlatterRebuild(bar)")
            && tabBar.contains("seamlessAdopt")
            && tabBar.contains("static func retryDelay(attempt: Int) -> TimeInterval")
            && tabBar.contains("static func buildPrewarmEntries(")
            && !tabBar.contains("UIView.animate(withDuration: 0.2)"),
            "GlassTabBar must suppress stock non-glass chrome from frame 0, prewarm from cached icons, seamlessly adopt real tabs without fade-in flash, guard activation rebuilds, and keep stock fallback safety")
    require(npb.contains("static func installAppearHook()")
            && npb.contains("UIView.performWithoutAnimation(applyGlassGeometry)")
            && npb.contains("hasOpaqueLayerBg"),
            "GlassNowPlayingBar must style on viewWillAppear, retry quickly on cold launch, detect layer-backed cards, and apply initial glass geometry without animation flash")
    let backup = readSource("Sources/EeveeSpotify/Settings/Models/SettingsBackup.swift")
    require(backup.contains("\"eeveeAppearanceMode\""),
            "SettingsBackup must include eeveeAppearanceMode for export/restore")
    require(tabBar.contains("createItemHit(in: stock, event: event)")
            && tabBar.contains("selectStockTab(")
            && !tabBar.contains("EeveeFireTap("),
            "GlassTabBar must preserve 7.6.0 selectStockTab and createItemHit touch handoff without gesture-replay EeveeFireTap")
}

private func checkScrollAndTabSwitchPerfWiring() {
    let adaptive = readSource("Sources/EeveeSpotifyC/AdaptiveTheme.m")
    let udWrapper = readSource("Sources/EeveeSpotify/Shared/Models/UserDefaultPropertyWrapper.swift")
    let npb = readSource("Sources/EeveeSpotify/LiquidGlass/GlassNowPlayingBar.x.swift")
    let tabBar = readSource("Sources/EeveeSpotify/LiquidGlass/GlassTabBar.x.swift")
    let collapse = readSource("Sources/EeveeSpotify/LiquidGlass/GlassDockCollapse.x.swift")
    let probes = readSource("Sources/EeveeSpotify/EeveeProbes.x.swift")
    let declutter = readSource("Sources/EeveeSpotify/Pages/HomeDeclutter.x.swift")
    let gradient = readSource("Sources/EeveeSpotify/Pages/HomeGradient.x.swift")
    let playlist = readSource("Sources/EeveeSpotify/Pages/GlassPlaylist.x.swift")

    require(adaptive.contains("gHasEverAppliedLightTheme")
            && adaptive.contains("markLightThemeApplied")
            && adaptive.contains("EeveeCurrentThemeGeneration")
            && adaptive.contains("getClassFlags")
            && adaptive.contains("sFrameTopoDict")
            && adaptive.contains("sFrameSurfaceDict")
            && adaptive.contains("invalidateFrameSurfaceCache")
            && adaptive.contains("invalidateFrameCacheForView")
            && adaptive.contains("forEachViewExcludingOwnSubtree")
            && adaptive.contains("containerHasEncoreOrShapeIcon")
            && adaptive.contains("colorPotentiallyNeedsLightTextMap")
            && adaptive.contains("clearAssociatedObjectIfPresent")
            && adaptive.contains("didMoveToSuperview")
            && adaptive.contains("sDeviceRGBSpace")
            && adaptive.contains("isBrightSpotifyAccentGreen")
            && adaptive.contains("viewOrLayerHasAccentFill")
            && adaptive.contains("clearToolbarChipDecorationKeepingEffect")
            && adaptive.contains("scheduleChipSubtreeResync")
            && adaptive.contains("@selector(setConfiguration:)"),
            "AdaptiveTheme must maintain dark-mode fast-path, class flag bitmask cache, per-frame topology/surface caches, icon pre-check, color pre-filters, own-subtree pruning, and light-mode chip state transition protection")
    require(udWrapper.contains("UserDefaultCache")
            && udWrapper.contains("NSLock")
            && !udWrapper.contains("var lock = os_unfair_lock_s()"),
            "UserDefault property wrapper must cache decoded values in memory with heap-safe lock protection")
    require(npb.contains("EeveeCurrentThemeGeneration()")
            && npb.contains("descendantViewCount")
            && npb.contains("cachedConnectItems")
            && npb.contains("cachedProgressViews")
            && npb.contains("lastAlignedCard")
            && !npb.contains("ts - lastLightSubtreeSync >= 0.35"),
            "GlassNowPlayingBar must avoid periodic subtree rescans on cache hit and cache Connect/progress/alignment work")
    require(tabBar.contains("needsScrollViewBottomEdgeSync")
            && tabBar.contains("hasAppliedClearStyle")
            && tabBar.contains("cachedFallbackTabBar")
            && tabBar.contains("modifiedEdgeScrollViews")
            && tabBar.contains("tabLabelCache")
            && tabBar.contains("tabIconCache"),
            "GlassTabBar must cache tab lookups, skip unnecessary clear-glass passes, and skip global ScrollView edge walks when clear glass is inactive")
    require(collapse.contains("if GlassTabBar.needsScrollViewBottomEdgeSync"),
            "GlassDockScrollHook must guard scroll bottom edge synchronization behind needsScrollViewBottomEdgeSync")
    require(!probes.contains("let notifOn = true"),
            "EeveeProbes must not unconditionally hook NSNotificationCenter when trace flags are off")
    require(declutter.contains("checkedFeed")
            && declutter.contains("checkedMarked")
            && !declutter.contains("names.joined()"),
            "HomeDeclutter must cache feed/marked verdicts together and short-circuit marker matching without joining all class names")
    require(gradient.contains("ChromeState") && gradient.contains("lastScanTime"),
            "HomeGradient.clearChrome must throttle repeated layout rescans")
    require(playlist.contains("let settled: Bool"),
            "PlaylistListPaint.dividerInset must settle non-track cells after initial mount instead of rescanning every second")
}

private func checkSideDrawerHorizontalStabilityWiring() {
    let collapse = readSource("Sources/EeveeSpotify/LiquidGlass/GlassDockCollapse.x.swift")
    let npb = readSource("Sources/EeveeSpotify/LiquidGlass/GlassNowPlayingBar.x.swift")
    let tabBar = readSource("Sources/EeveeSpotify/LiquidGlass/GlassTabBar.x.swift")

    require(!collapse.contains("let spanInOverlay = overlay.convert(spanRectInWindow, from: window)")
            && collapse.contains("let localMinX = (overlayW - localSpanW) / 2")
            && collapse.contains("let localMaxX = localMinX + localSpanW"),
            "GlassDockCollapse must compute circle horizontal positions in overlay-local coordinates so side drawer translation never shifts them left")
    require(!npb.contains("let spanMinXInHost = span.minX - hostMinXInWindow")
            && npb.contains("let spanMinXInHost = (hostW - localSpanW) / 2")
            && npb.contains("let isHorizontallyTranslated = abs(hostMinXInWindow - expectedCenteredMinX) > 4"),
            "GlassNowPlayingBar must compute collapsed inline alignment in host-local coordinates and guard expanded alignment during side drawer translation")
    require(tabBar.contains("let isHorizontallyCentered = rect.minX >= 0 && rect.maxX <= window.bounds.width")
            && tabBar.contains("if !GlassDockCollapse.isCollapsed && isHorizontallyCentered"),
            "GlassTabBar must only cache horizontally centered platter rects so side drawer translation never pollutes cachedExpandedPlatterWinRect")
    require(tabBar.contains("syncStatusBannerBackdrop(on: bannerBar, show:")
            && tabBar.contains("if options.useClearGlass")
            && tabBar.contains("restoreExtendedBannerContentIfNeeded()"),
            "GlassTabBar must extend transparent content behind the status banner only when Clear Glass Dock is enabled, and render a seamless matching backdrop under the pill when Clear Glass Dock is off")
}

private func checkInvertPageHostWiring() {
    let adaptive = readSource("Sources/EeveeSpotifyC/AdaptiveTheme.m")
    require(adaptive.contains("EeveeClsFlagInvertPageHost")
            && adaptive.contains("PlaylistsProfileVisibilityContentView")
            && adaptive.contains("applyInvertPageHostTheme")
            && adaptive.contains("syncInvertPageCoverCounterFilters")
            && adaptive.contains("restoreInvertPageHostTheme"),
            "AdaptiveTheme must adapt the pure SwiftUI Profile playlists visibility page with one hue-preserving invert filter, counter-invert cover art, and restore cleanly in Dark mode")
    require(!adaptive.contains("eeveeDumpProfileDiagForVC") && !adaptive.contains("eevee_profile_diag"),
            "Temporary on-device diagnostic probe must never ship")
}

private func checkViewDidLoadTraitSafetyAndBidirectionalLaunchWiring() {
    let adaptive = readSource("Sources/EeveeSpotifyC/AdaptiveTheme.m")
    require(adaptive.contains("static NSInteger gInViewDidLoadDepth = 0;")
            && adaptive.contains("if (!vc || gInViewDidLoadDepth > 0) return;"),
            "AdaptiveTheme must guard syncVCInterfaceStyle against synchronous traitCollectionDidChange re-entrancy during UIViewController.viewDidLoad")
    if let start = adaptive.range(of: "// 13B. UIViewController.viewDidLoad"),
       let end = adaptive.range(of: "// 16. Live OS Dark/Light detection") {
        let codeOnly = adaptive[start.lowerBound..<end.lowerBound]
            .split(separator: "\n", omittingEmptySubsequences: false)
            .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
            .joined(separator: "\n")
        require(!codeOnly.contains("syncVCInterfaceStyle(") && !codeOnly.contains("overrideUserInterfaceStyle"),
                "UIViewController.viewDidLoad swizzle must never call syncVCInterfaceStyle or mutate overrideUserInterfaceStyle before subclass viewDidLoad finishes adding subviews")
    } else {
        require(false, "Expected 13B. UIViewController.viewDidLoad and 16. Live OS Dark/Light detection sections in AdaptiveTheme.m")
    }
    require(adaptive.contains("if (EeveeIsLightThemeActive() || flipped)")
            && adaptive.contains("if (nowLight || flipped || (!nowLight && atomic_load_explicit(&gHasEverAppliedLightTheme, memory_order_relaxed)))"),
            "AdaptiveTheme cold-launch scene/launch handlers must bidirectionally reconcile Light->Dark and Dark->Light transitions")
}

private func checkMiniPlayerHitTestPassthroughProtectionWiring() {
    let npb = readSource("Sources/EeveeSpotify/LiquidGlass/GlassNowPlayingBar.x.swift")
    let collapse = readSource("Sources/EeveeSpotify/LiquidGlass/GlassDockCollapse.x.swift")
    let liquid = readSource("Sources/EeveeSpotify/LiquidGlass/LiquidGlass.x.swift")

    require(npb.contains("static func pointInCapsule(_ point: CGPoint, bounds: CGRect) -> Bool")
            && npb.contains("static func isEffectivelyVisible(_ view: UIView, in window: UIWindow) -> Bool")
            && npb.contains("static func isView(_ candidate: UIView, behind target: UIView) -> Bool")
            && npb.contains("static func hitTestCard(in window: UIWindow, point: CGPoint, with event: UIEvent?) -> UIView?"),
            "GlassNowPlayingBar must provide capsule hit-testing, ancestor visibility, and LCA z-order helpers")
    require(collapse.contains("struct GlassDockHitTestGroup: HookGroup")
            && collapse.contains("enum GlassDockHitTestRescue")
            && collapse.contains("class GlassDockWindowHitTestHook: ClassHook<UIWindow>")
            && collapse.contains("window.rootViewController?.presentedViewController == nil")
            && collapse.contains("GlassNowPlayingBar.hitTestCard(in: window, point: point, with: event)")
            && collapse.contains("GlassDockCollapse.hitTestCircleButtons(in: window, point: point, with: event)"),
            "GlassDockCollapse must install UIWindow hit-test rescue with modal guard and LCA checks to prevent mini player taps passing through to song rows")
    require(liquid.contains("activate(GlassDockHitTestGroup(), GlassDockWindowHitTestHook.targetName)"),
            "activateLiquidGlass must activate GlassDockHitTestGroup when tabBar or nowPlaying is enabled")
}

checkWidthSyncWiring()
checkDockCollapseWiring()
checkClearGlassDockWiring()
checkProgressBarAndFewTabsCollapseWiring()
checkAdaptiveLightDarkThemeWiring()
checkBannerTabBarHeightProtectionWiring()
checkMiniPlayerIconAndUnifiedGlassSheetsWiring()
checkColdLaunchZeroFlashWiring()
checkScrollAndTabSwitchPerfWiring()
checkSideDrawerHorizontalStabilityWiring()
checkInvertPageHostWiring()
checkViewDidLoadTraitSafetyAndBidirectionalLaunchWiring()
checkMiniPlayerHitTestPassthroughProtectionWiring()
print("Glass dock collapse, width sync, clear glass dock, progress bar, banner height, mini player icons, unified glass sheets, cold-launch zero-flash, adaptive theme, scroll/tab perf, side-drawer stability, and mini player anti-passthrough regression tests passed")
