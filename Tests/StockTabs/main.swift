import Foundation

private func check(_ titles: [String], home: Int?, search: Int?, _ message: String) {
    guard StockTabs.index(search: false, titles: titles) == home,
          StockTabs.index(search: true, titles: titles) == search else { fatalError("FAIL: \(message)") }
}

check(["Home", "Search", "Your Library", "Create"], home: 0, search: 1, "English titles")
check(["Search", "Home", "Your Library"], home: 1, search: 0, "a known title wins over the position")
check(["Accueil", "Recherche", "Bibliothèque", "Créer"], home: 0, search: 1, "French search title is not a keyword")
check(["Strona główna", "Wyszukiwanie", "Biblioteka"], home: 0, search: 1, "no title is a keyword")
check(["", "", ""], home: 0, search: 1, "titles not loaded yet")
check(["Home"], home: 0, search: 0, "a single tab")
check([], home: nil, search: nil, "no tabs")

// GlassTabBar.x.swift is an Orion hook, so its use of Spotify's order is checked in the source.
let path = "Sources/EeveeSpotify/LiquidGlass/GlassTabBar.x.swift"
guard let source = try? String(contentsOfFile: path, encoding: .utf8),
      let start = source.range(of: "static func selectStockTab("),
      let end = source.range(of: "let stockCount = stockViews.count", range: start.upperBound..<source.endIndex),
      source[start.upperBound..<end.lowerBound].contains("visibleTabs(in: ") else {
    fatalError("FAIL: selectStockTab must count tabs in Spotify's order, not in the bar's")
}
print("Stock tab tests passed")
