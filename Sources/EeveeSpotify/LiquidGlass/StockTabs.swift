import Foundation

enum StockTabs {
    private static let homeKeywords = ["home", "主页", "主頁", "首頁", "ホーム", "inicio", "accueil", "start", "главная", "홈"]
    private static let searchKeywords = ["search", "搜索", "搜尋", "検索", "buscar", "rechercher", "suche", "cerca", "поиск", "검색", "find"]

    // Home or Search among the titles of Spotify's own tabs, given in Spotify's order: Home is first and
    // Search second there, which finds them in the languages the keywords do not cover.
    static func index(search: Bool, titles: [String]) -> Int? {
        let keywords = search ? searchKeywords : homeKeywords
        let named = titles.firstIndex { title in
            let title = title.lowercased()
            return keywords.contains { title.contains($0) }
        }
        return named ?? (search && titles.count > 1 ? 1 : titles.indices.first)
    }
}
