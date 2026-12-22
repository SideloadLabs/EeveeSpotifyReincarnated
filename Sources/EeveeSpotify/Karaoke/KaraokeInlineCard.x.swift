import Orion
import SwiftUI
import UIKit

struct KaraokeInlineCardGroup: HookGroup {}
struct KaraokeInlineFullscreenGroup: HookGroup {}

/// Puts the mini word-synced view in place of the text of Spotify's
/// lyrics card under the player
enum KaraokeInlineCard {
    static let contentViewName = "_TtC22Lyrics_CardElementImpl15CardContentView"
    static let fullscreenViewName = "_TtC32Lyrics_FullscreenElementPageImpl14FullscreenView"

    /// The hook is only worth installing when the class exists and is
    /// really a UIView; a different shape on another Spotify build
    /// simply leaves the old "Custom Lyrics view" button in charge.
    static var isSupported: Bool {
        guard let cls = findTweakClass(contentViewName) else { return false }
        return cls is UIView.Type
    }

    static var isEnabled: Bool {
        let options = UserDefaults.karaokeOptions
        return options.enabled && options.inlineMiniView && UserDefaults.customLyricsViewSourceAllowed
    }
}

private var hostKey: UInt8 = 0

@available(iOS 15.0, *)
final class KaraokeMiniLyricsHost: UIView {
    private var hostingView: UIView?
    private var refreshTimer: Timer?
    private weak var container: UIView?

    static func attach(to container: UIView) {
        guard KaraokeInlineCard.isEnabled else {
            (objc_getAssociatedObject(container, &hostKey) as? KaraokeMiniLyricsHost)?.setCustomActive(false)
            return
        }
        let host: KaraokeMiniLyricsHost
        if let existing = objc_getAssociatedObject(container, &hostKey) as? KaraokeMiniLyricsHost {
            host = existing
        } else {
            host = KaraokeMiniLyricsHost()
            host.container = container
            host.install()
            objc_setAssociatedObject(container, &hostKey, host, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        }
        if host.superview !== container { container.addSubview(host) }
        host.frame = container.bounds
        host.refresh()
    }

    static func relayout(in container: UIView) {
        guard let host = objc_getAssociatedObject(container, &hostKey) as? KaraokeMiniLyricsHost else { return }
        host.frame = container.bounds
        container.bringSubviewToFront(host)
        host.refresh()
    }

    private func install() {
        backgroundColor = .clear
        let hosting = UIHostingController(rootView: KaraokeMiniLyricsView())
        hosting.view.backgroundColor = .clear
        hosting.view.translatesAutoresizingMaskIntoConstraints = false
        addSubview(hosting.view)
        NSLayoutConstraint.activate([
            hosting.view.leadingAnchor.constraint(equalTo: leadingAnchor),
            hosting.view.trailingAnchor.constraint(equalTo: trailingAnchor),
            hosting.view.topAnchor.constraint(equalTo: topAnchor),
            hosting.view.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
        hostingView = hosting.view
        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(openFullView)))
    }

    @objc private func openFullView() {
        KaraokeOverlayPresenter.present()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        refreshTimer?.invalidate()
        refreshTimer = nil
        guard window != nil else { return }
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            self?.refresh()
        }
    }

    /// Shows the mini view exactly while custom lyrics exist for the
    /// playing song, hiding Spotify's own text then and only then.
    func refresh() {
        let active = KaraokeInlineCard.isEnabled && KaraokeOverlayPresenter.isAvailableForCurrentTrack()
        setCustomActive(active)
    }

    func setCustomActive(_ active: Bool) {
        isHidden = !active
        guard let container else { return }
        for view in container.subviews where view !== self {
            view.alpha = active ? 0 : 1
        }
    }
}

class KaraokeInlineCardContentHook: ClassHook<UIView> {
    typealias Group = KaraokeInlineCardGroup
    static let targetName = KaraokeInlineCard.contentViewName

    func didMoveToWindow() {
        orig.didMoveToWindow()
        guard #available(iOS 15.0, *), target.window != nil else { return }
        KaraokeMiniLyricsHost.attach(to: target)
    }

    func layoutSubviews() {
        orig.layoutSubviews()
        guard #available(iOS 15.0, *) else { return }
        KaraokeMiniLyricsHost.relayout(in: target)
    }
}

class KaraokeInlineFullscreenHook: ClassHook<UIView> {
    typealias Group = KaraokeInlineFullscreenGroup
    static let targetName = KaraokeInlineCard.fullscreenViewName

    func didMoveToWindow() {
        orig.didMoveToWindow()
        guard target.window != nil, KaraokeInlineCard.isEnabled,
              KaraokeOverlayPresenter.isAvailableForCurrentTrack() else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            KaraokeOverlayPresenter.present()
        }
    }
}

func activateKaraokeInlineCard() {
    guard #available(iOS 15.0, *), UserDefaults.customLyricsViewSourceAllowed else { return }
    guard KaraokeInlineCard.isSupported else {
        eeveeLog("[EeveeSpotify][Karaoke] Inline lyrics card skipped: CardContentView missing or not a UIView")
        return
    }
    KaraokeInlineCardGroup().activate()
    if findTweakClass(KaraokeInlineCard.fullscreenViewName) is UIView.Type {
        KaraokeInlineFullscreenGroup().activate()
    }
    eeveeLog("[EeveeSpotify][Karaoke] Inline lyrics card hook active")
}
