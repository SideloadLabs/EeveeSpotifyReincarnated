import Foundation

enum GlassTabSelectionAction: Equatable {
    case ignore
    case switchTab
    case popToRoot
    case scrollToTop
}

enum GlassTabRetapPolicy: Equatable {
    /// Normal stock tab re-tap: run SPTTabBarSelectionController predicates, then pop or scroll to top.
    case allow
    /// Leaving a pushed overlay (e.g. a Custom Tab hosted on this tab's nav stack): pop back to root
    /// without invoking Search selection predicates or scrolling.
    case popOnly
    /// Non-retap selection (launch tab, Create-menu dismissal): switch tabs when different, no-op when same.
    case ignore
}

// Mirrors Spotify's NavigationUI_TabBarImpl.TabBarView + TabBarContainerImpl tap flow without
// replaying gestures on hidden stock views or fanning out through SPTTabBarLogger:
// 1. When switching to another tab, assign container.selectedViewController directly without calling
//    shouldSelectViewController: (which in Spotify only exists on Browse/Search and opens the Search
//    input if PageFocus.isFocused() has not transitioned to disappeared yet).
// 2. When re-tapping the already-selected tab under `.allow`, ask nav.topViewController's
//    shouldSelectViewController: and nav.viewControllers.first's shouldRootSelectViewController:
//    (which is how Search/Browse opens the search input), then popToRoot if pushed deeper, else
//    spt_scrollToTop on the root page.
enum GlassTabSelection {
    // Programmatic layout/sync feedback bursts fire at 3-5 ms intervals; keep the guard wide
    // enough to drop them without swallowing fast human double-taps (120-250 ms).
    static let feedbackBurstWindow: Double = 0.08

    static func isFeedbackBurst(
        ordinal: Int,
        lastSelectOrdinal: Int?,
        lastStockOrdinal: Int?,
        elapsed: Double
    ) -> Bool {
        ordinal == lastSelectOrdinal
            && ordinal == lastStockOrdinal
            && elapsed < feedbackBurstWindow
    }

    static func resolve(
        isAlreadySelected: Bool,
        retapPolicy: GlassTabRetapPolicy = .allow,
        stackDepth: Int,
        shouldSelect: () -> Bool,
        shouldRootSelect: () -> Bool
    ) -> GlassTabSelectionAction {
        if !isAlreadySelected {
            return .switchTab
        }
        switch retapPolicy {
        case .ignore:
            return .ignore
        case .popOnly:
            return stackDepth > 1 ? .popToRoot : .ignore
        case .allow:
            guard shouldSelect() else { return .ignore }
            guard shouldRootSelect() else { return .ignore }
            return stackDepth > 1 ? .popToRoot : .scrollToTop
        }
    }
}
