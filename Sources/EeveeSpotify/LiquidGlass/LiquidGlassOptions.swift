import UIKit

struct LiquidGlassOptions: Codable, Equatable {
    var enabled = false
    var spotifyGlass = true
    var tabBar = true
    var nowPlayingBar = true
    var newPlayerDesign = false
    var search: Bool?
    var home: Bool?
    var playlist: Bool?
    var lyricsView: Bool?
    /// Offline / No Internet banner as a floating capsule at the top; nil means on.
    var statusBanner: Bool?
}

struct TabBarOptions: Codable, Equatable {
    var order: [String] = []
    var hidden: [String] = []
    var hideLabels = false
    var launchTab: String?
    var albumTint: Bool?
    var scrollCollapse: Bool?
    var clearGlass: Bool?
    var custom: [CustomTab]?

    var collapseOnScroll: Bool {
        get { scrollCollapse != false }
        set { scrollCollapse = newValue ? nil : false }
    }

    var useClearGlass: Bool {
        get { clearGlass == true }
        set { clearGlass = newValue ? true : nil }
    }

    var customTabs: [CustomTab] {
        get { custom ?? [] }
        set { custom = newValue.isEmpty ? nil : newValue }
    }

    func arrange<T>(_ tabs: [T], title: (T) -> String?) -> [T] {
        let rank = Dictionary(order.enumerated().map { ($1, $0) }) { first, _ in first }
        let visible = tabs.enumerated()
            .filter { !hidden.contains(title($1) ?? "") }
            .sorted { (rank[title($0.1) ?? ""] ?? order.count + $0.0, $0.0) < (rank[title($1.1) ?? ""] ?? order.count + $1.0, $1.0) }
            .map(\.1)
        return visible.isEmpty ? tabs : visible
    }
}

struct CustomTab: Codable, Equatable, Hashable {
    var title: String
    var uri: String
    var sfSymbol: String

    var key: String { "uri:" + uri }
    var displayTitle: String { Self.presets.first { $0.uri == uri }?.title ?? title }
    var image: UIImage? { UIImage(systemName: sfSymbol) ?? UIImage(systemName: "star.fill") }

    // Spotify's own tabs are outlined until selected; the outline is the symbol without ".fill" when one exists.
    var outlineImage: UIImage? {
        let outline = sfSymbol.hasSuffix(".fill") ? String(sfSymbol.dropLast(5)) : sfSymbol
        return UIImage(systemName: outline) ?? image
    }

    static let presets = [
        CustomTab(title: "tab_liked_songs".localized, uri: "spotify:collection:tracks", sfSymbol: "heart.fill"),
        CustomTab(title: "tab_downloads".localized, uri: "spotify:collection:downloads", sfSymbol: "arrow.down.circle.fill"),
        CustomTab(title: "tab_podcasts".localized, uri: "spotify:collection:podcasts", sfSymbol: "mic.fill"),
        CustomTab(title: "tab_queue".localized, uri: "spotify:now-playing:queue", sfSymbol: "list.bullet"),
    ]

    static func uri(from text: String) -> String? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let parts = URLComponents(string: text) else { return nil }
        if parts.scheme?.lowercased() == "spotify", text.count > 8 { return text }
        guard parts.scheme?.lowercased().hasPrefix("http") == true, parts.host?.lowercased() == "open.spotify.com" else { return nil }
        var path = parts.path.split(separator: "/").map(String.init)
        if path.first?.hasPrefix("intl-") == true { path.removeFirst() }
        return path.count >= 2 ? "spotify:" + path.joined(separator: ":") : nil
    }
}

struct NowPlayingBarOptions: Codable, Equatable {
    var albumTint = true
    var roundArtwork = false
    var hideConnect = false
    var hideProgressBar: Bool?

    var hidesProgressBar: Bool {
        get { hideProgressBar != false }
        set { hideProgressBar = newValue ? nil : false }
    }
}

struct PlayerOptions: Codable, Equatable {
    var backdrop = true
    var glassLyricsCard = true
    var hidden: [PlayerPart]?

    var hiddenParts: [PlayerPart] {
        get { hidden ?? [] }
        set { hidden = newValue }
    }
}

struct PlaylistOptions: Codable, Equatable {
    var fullCover = false
    var dividers = false
    var hideFind = false
    var hidden: [PlaylistPart]?

    var hiddenParts: [PlaylistPart] {
        get { hidden ?? [] }
        set { hidden = newValue.isEmpty ? nil : newValue }
    }
}

enum PlaylistPart: String, CaseIterable, Codable {
    case description, creator, metadata, pills
}


// Tolerant decoding for every glass option struct. The synthesized
// Decodable ignores property defaults: a stored JSON missing any
// non-optional field (written by a build before that field existed,
// or by a settings backup) fails the whole decode, the
// UserDefault wrapper silently substitutes the default value, and
// Liquid Glass comes up disabled for the launch even though the
// user enabled it — the "glass sometimes disappears" report
// (2026-12-14, same family as upstream #274, where touching the
// settings preview rewrote a complete JSON and the glass came
// back). Missing fields now fall back to their defaults instead
// of discarding the whole struct. In extensions so the memberwise
// initializers stay available.
extension LiquidGlassOptions {
    private enum CodingKeys: String, CodingKey {
        case enabled, spotifyGlass, tabBar, nowPlayingBar, newPlayerDesign
        case search, home, playlist, lyricsView, statusBanner
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try container.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
        spotifyGlass = try container.decodeIfPresent(Bool.self, forKey: .spotifyGlass) ?? true
        tabBar = try container.decodeIfPresent(Bool.self, forKey: .tabBar) ?? true
        nowPlayingBar = try container.decodeIfPresent(Bool.self, forKey: .nowPlayingBar) ?? true
        newPlayerDesign = try container.decodeIfPresent(Bool.self, forKey: .newPlayerDesign) ?? false
        search = try container.decodeIfPresent(Bool.self, forKey: .search)
        home = try container.decodeIfPresent(Bool.self, forKey: .home)
        playlist = try container.decodeIfPresent(Bool.self, forKey: .playlist)
        lyricsView = try container.decodeIfPresent(Bool.self, forKey: .lyricsView)
        statusBanner = try container.decodeIfPresent(Bool.self, forKey: .statusBanner)
    }
}

extension TabBarOptions {
    private enum CodingKeys: String, CodingKey {
        case order, hidden, hideLabels, launchTab, albumTint, scrollCollapse, clearGlass, custom
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        order = try container.decodeIfPresent([String].self, forKey: .order) ?? []
        hidden = try container.decodeIfPresent([String].self, forKey: .hidden) ?? []
        hideLabels = try container.decodeIfPresent(Bool.self, forKey: .hideLabels) ?? false
        launchTab = try container.decodeIfPresent(String.self, forKey: .launchTab)
        albumTint = try container.decodeIfPresent(Bool.self, forKey: .albumTint)
        scrollCollapse = try container.decodeIfPresent(Bool.self, forKey: .scrollCollapse)
        clearGlass = try container.decodeIfPresent(Bool.self, forKey: .clearGlass)
        custom = try container.decodeIfPresent([CustomTab].self, forKey: .custom)
    }
}

extension NowPlayingBarOptions {
    private enum CodingKeys: String, CodingKey {
        case albumTint, roundArtwork, hideConnect, hideProgressBar
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        albumTint = try container.decodeIfPresent(Bool.self, forKey: .albumTint) ?? true
        roundArtwork = try container.decodeIfPresent(Bool.self, forKey: .roundArtwork) ?? false
        hideConnect = try container.decodeIfPresent(Bool.self, forKey: .hideConnect) ?? false
        hideProgressBar = try container.decodeIfPresent(Bool.self, forKey: .hideProgressBar)
    }
}

extension PlayerOptions {
    private enum CodingKeys: String, CodingKey {
        case backdrop, glassLyricsCard, hidden
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        backdrop = try container.decodeIfPresent(Bool.self, forKey: .backdrop) ?? true
        glassLyricsCard = try container.decodeIfPresent(Bool.self, forKey: .glassLyricsCard) ?? true
        hidden = try container.decodeIfPresent([PlayerPart].self, forKey: .hidden)
    }
}

extension PlaylistOptions {
    private enum CodingKeys: String, CodingKey {
        case fullCover, dividers, hideFind, hidden
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        fullCover = try container.decodeIfPresent(Bool.self, forKey: .fullCover) ?? false
        dividers = try container.decodeIfPresent(Bool.self, forKey: .dividers) ?? false
        hideFind = try container.decodeIfPresent(Bool.self, forKey: .hideFind) ?? false
        hidden = try container.decodeIfPresent([PlaylistPart].self, forKey: .hidden)
    }
}

extension Notification.Name {
    static let eeveeTabBarOptionsChanged = Notification.Name("EeveeTabBarOptionsChanged")
    static let eeveePlaylistOptionsChanged = Notification.Name("EeveePlaylistOptionsChanged")
    static let eeveeNowPlayingBarOptionsChanged = Notification.Name("EeveeNowPlayingBarOptionsChanged")
}

extension UserDefaults {
    @UserDefault(key: "eeveeLiquidGlassOptions", defaultValue: LiquidGlassOptions())
    static var liquidGlassOptions

    @UserDefault(key: "eeveeTabBarOptions", defaultValue: TabBarOptions())
    static var tabBarOptions

    @UserDefault(key: "eeveeNowPlayingBarOptions", defaultValue: NowPlayingBarOptions())
    static var nowPlayingBarOptions

    @UserDefault(key: "eeveePlayerOptions", defaultValue: PlayerOptions())
    static var playerOptions

    @UserDefault(key: "eeveePlaylistOptions", defaultValue: PlaylistOptions())
    static var playlistOptions

    @UserDefault(key: "eeveeKnownTabs", defaultValue: [String]())
    static var knownTabs

    // "TabBar.Item.*" accessibility identities of stock items identified as
    // create (action) items, learned from the stronger runtime signals in
    // GlassTabBar so the items can be re-identified by identity alone when
    // a bar's item subtrees are realized differently.
    @UserDefault(key: "eeveeKnownCreateTabIdentities", defaultValue: [String]())
    static var knownCreateTabIdentities
}
