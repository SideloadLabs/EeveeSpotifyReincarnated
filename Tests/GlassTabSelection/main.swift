import Foundation

private func require(_ condition: @autoclosure () -> Bool, _ message: String) {
    if !condition() {
        fatalError("FAIL: \(message)")
    }
}

// 1. Switching to a different tab returns .switchTab directly without invoking re-tap predicates
//    (avoids BrowseTabBarSelectionController opening Search if PageFocus.isFocused() is stale).
do {
    var calledPredicate = false
    let action = GlassTabSelection.resolve(
        isAlreadySelected: false,
        stackDepth: 1,
        shouldSelect: { calledPredicate = true; return false },
        shouldRootSelect: { calledPredicate = true; return false }
    )
    require(action == .switchTab, "switching tab should return .switchTab")
    require(!calledPredicate, "switching tab must not call shouldSelect or shouldRootSelect")
}

// 2. If shouldSelect returns false on re-tap (e.g. Search root opening search input), ignore without calling shouldRootSelect.
do {
    var calledRoot = false
    let action = GlassTabSelection.resolve(
        isAlreadySelected: true,
        stackDepth: 1,
        shouldSelect: { false },
        shouldRootSelect: { calledRoot = true; return true }
    )
    require(action == .ignore, "shouldSelect == false must return .ignore")
    require(!calledRoot, "shouldRootSelect must not run after shouldSelect returned false")
}

// 3. Re-tapping an active tab with pushed pages returns .popToRoot after checking shouldRootSelect.
do {
    var order: [String] = []
    let action = GlassTabSelection.resolve(
        isAlreadySelected: true,
        stackDepth: 3,
        shouldSelect: { order.append("shouldSelect"); return true },
        shouldRootSelect: { order.append("shouldRootSelect"); return true }
    )
    require(action == .popToRoot, "re-tap with stackDepth > 1 must return .popToRoot")
    require(order == ["shouldSelect", "shouldRootSelect"], "re-tap must evaluate shouldSelect then shouldRootSelect")
}

// 4. Re-tapping an active tab already at root returns .scrollToTop.
do {
    let action = GlassTabSelection.resolve(
        isAlreadySelected: true,
        stackDepth: 1,
        shouldSelect: { true },
        shouldRootSelect: { true }
    )
    require(action == .scrollToTop, "re-tap at root must return .scrollToTop")
}

// 5. Re-tapping an active tab where shouldRootSelect handles it (returns false) must not pop or scroll.
do {
    let action = GlassTabSelection.resolve(
        isAlreadySelected: true,
        stackDepth: 2,
        shouldSelect: { true },
        shouldRootSelect: { false }
    )
    require(action == .ignore, "shouldRootSelect == false must suppress popToRoot/scrollToTop")
}

// 5b. Non-retap selections (launch tab, Create-menu dismissal -> retapPolicy: .ignore) must not pop,
//     scroll, or open Search on the already-active tab, while still switching to a different tab.
do {
    var calledPredicate = false
    let sameTab = GlassTabSelection.resolve(
        isAlreadySelected: true,
        retapPolicy: .ignore,
        stackDepth: 3,
        shouldSelect: { calledPredicate = true; return true },
        shouldRootSelect: { calledPredicate = true; return true }
    )
    require(sameTab == .ignore, "retapPolicy .ignore on active tab must return .ignore")
    require(!calledPredicate, "retapPolicy .ignore on active tab must not invoke selection predicates")

    let otherTab = GlassTabSelection.resolve(
        isAlreadySelected: false,
        retapPolicy: .ignore,
        stackDepth: 1,
        shouldSelect: { calledPredicate = true; return false },
        shouldRootSelect: { calledPredicate = true; return false }
    )
    require(otherTab == .switchTab, "retapPolicy .ignore on a different tab must still switch")
    require(!calledPredicate, "switching tab under .ignore must not invoke selection predicates")
}

// 5c. Returning from a pushed Custom Tab to its host stock tab (retapPolicy: .popOnly) must pop back
//     to root without invoking Search predicates (shouldSelect / shouldRootSelect) or scrolling.
do {
    var calledPredicate = false
    let popped = GlassTabSelection.resolve(
        isAlreadySelected: true,
        retapPolicy: .popOnly,
        stackDepth: 2,
        shouldSelect: { calledPredicate = true; return false },
        shouldRootSelect: { calledPredicate = true; return false }
    )
    require(popped == .popToRoot, "retapPolicy .popOnly with pushed pages must pop to root")
    require(!calledPredicate, "retapPolicy .popOnly must not invoke selection predicates")

    let atRoot = GlassTabSelection.resolve(
        isAlreadySelected: true,
        retapPolicy: .popOnly,
        stackDepth: 1,
        shouldSelect: { calledPredicate = true; return true },
        shouldRootSelect: { calledPredicate = true; return true }
    )
    require(atRoot == .ignore, "retapPolicy .popOnly at root must return .ignore")
    require(!calledPredicate, "retapPolicy .popOnly at root must not invoke selection predicates")

    let otherTab = GlassTabSelection.resolve(
        isAlreadySelected: false,
        retapPolicy: .popOnly,
        stackDepth: 2,
        shouldSelect: { calledPredicate = true; return false },
        shouldRootSelect: { calledPredicate = true; return false }
    )
    require(otherTab == .switchTab, "retapPolicy .popOnly on a different tab must still switch")
}

// 6. Feedback burst guard blocks 3-5 ms layout loops but allows fast human double-taps (~150 ms) and tab switches.
require(
    GlassTabSelection.isFeedbackBurst(ordinal: 1, lastSelectOrdinal: 1, lastStockOrdinal: 1, elapsed: 0.005),
    "5 ms same-ordinal feedback must be treated as burst"
)
require(
    !GlassTabSelection.isFeedbackBurst(ordinal: 1, lastSelectOrdinal: 1, lastStockOrdinal: 1, elapsed: 0.12),
    "120 ms human double-tap must not be swallowed by burst guard"
)
require(
    !GlassTabSelection.isFeedbackBurst(ordinal: 2, lastSelectOrdinal: 1, lastStockOrdinal: 1, elapsed: 0.005),
    "switching to another ordinal within 5 ms must not be treated as burst"
)

// 7. Source-level wiring check for GlassTabBar.x.swift (Orion hook cannot compile on macOS host).
let path = "Sources/EeveeSpotify/LiquidGlass/GlassTabBar.x.swift"
guard let source = try? String(contentsOfFile: path, encoding: .utf8) else {
    fatalError("FAIL: could not read \(path)")
}
require(source.contains("GlassTabSelection.resolve("), "GlassTabBar must route selection through GlassTabSelection.resolve")
require(source.contains("GlassTabSelection.isFeedbackBurst("), "GlassTabBar must use GlassTabSelection.isFeedbackBurst")
require(source.contains("retapPolicy: .ignore"), "Create-menu dismissal and launch tab must not trigger active-tab re-tap")
require(source.contains("retapPolicy: wasCustomSelected ? .popOnly : .allow"), "leaving a Custom Tab must use .popOnly instead of full re-tap")
require(source.contains("selectStockTab(tab, among: tabs, retapPolicy: .ignore)"), "applyLaunchTab must pass retapPolicy: .ignore")
require(source.contains("lastSelectTime = now"), "burst guard must slide lastSelectTime while dropping feedback repeats")
require(source.contains("\"shouldSelectViewController:\""), "GlassTabBar must query SPTTabBarSelectionController.shouldSelectViewController:")
require(source.contains("\"shouldRootSelectViewController:\""), "GlassTabBar must query SPTTabBarSelectionController.shouldRootSelectViewController:")
require(source.contains("\"spt_scrollToTop\""), "GlassTabBar must invoke spt_scrollToTop when re-tapping a root tab")
require(source.contains("popToRootViewController(animated: true)"), "GlassTabBar must pop to root when re-tapping a tab with pushed pages")
require(!source.contains("EeveeFireTap("), "GlassTabBar must never reintroduce EeveeFireTap gesture replay")

print("GlassTabSelection tests passed")
