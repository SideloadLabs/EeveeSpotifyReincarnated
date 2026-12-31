import Orion
import SwiftUI
import UIKit

struct KaraokeInlineCardGroup: HookGroup {}

enum KaraokeInlineCard {
    static let contentViewName = "_TtC22Lyrics_CardElementImpl15CardContentView"

    /// Looked up once, when the card's hook is activated.
    static let isSupported: Bool = {
        guard let cls = findTweakClass(contentViewName) else { return false }
        return cls is UIView.Type
    }()

    static var isEnabled: Bool {
        let options = UserDefaults.karaokeOptions
        return options.enabled && options.inlineMiniView && UserDefaults.customLyricsViewSourceAllowed
    }
}

private var hostKey: UInt8 = 0

@available(iOS 15.0, *)
final class KaraokeMiniLyricsHost: UIView, UIGestureRecognizerDelegate {
    private var hostingView: UIView?
    private var backdropView: UIView?
    // Weak: the container keeps this host, so holding it (or its views) here would keep both forever.
    private struct SavedColor {
        weak var view: UIView?
        let color: UIColor
    }
    private var savedColors: [SavedColor] = []
    private var tap: UITapGestureRecognizer?
    private var observers: [NSObjectProtocol] = []
    private weak var container: UIView?

    static func attach(to container: UIView) {
        let host: KaraokeMiniLyricsHost
        if let existing = objc_getAssociatedObject(container, &hostKey) as? KaraokeMiniLyricsHost {
            host = existing
        } else {
            guard KaraokeInlineCard.isEnabled else { return }
            host = KaraokeMiniLyricsHost()
            host.container = container
            host.isHidden = true
            host.isUserInteractionEnabled = false
            host.startObserving()
            objc_setAssociatedObject(container, &hostKey, host, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        }
        host.place()
        host.refresh()
    }

    static func relayout(in container: UIView) {
        if let host = objc_getAssociatedObject(container, &hostKey) as? KaraokeMiniLyricsHost {
            // The card first appears without a height, and lyrics found before that send no more notices.
            if !host.hadHeight, container.bounds.height > 1 { host.refresh() } else { host.place() }
        } else if KaraokeInlineCard.isEnabled {
            // The setting may have been switched on after the card first appeared.
            attach(to: container)
        }
    }

    private var lastLoggedFrame = CGRect.null
    /// Whether the card had a height at the last refresh.
    private var hadHeight = false

    private func place() {
        guard let container else { return }
        guard let card = cardView else {
            if superview !== container { container.addSubview(self) }
            if frame != container.bounds { frame = container.bounds }
            return
        }
        if superview !== card { card.addSubview(self) }
        let content = container.convert(container.bounds, to: card)
        let top = max(0, content.minY)
        let target = CGRect(x: content.minX, y: top, width: content.width, height: max(content.height, card.bounds.height - top))
        if frame != target { frame = target }
        if let backdrop = backdropView, backdrop.superview === card, backdrop.frame != card.bounds {
            backdrop.frame = card.bounds
        }
        if target != lastLoggedFrame {
            lastLoggedFrame = target
            writeDebugLog("[Karaoke][Mini] card=\(card.bounds.size) content=\(content) mini=\(target)")
        }
    }

    private func startObserving() {
        guard observers.isEmpty else { return }
        let center = NotificationCenter.default
        let names: [Notification.Name] = [
            .eeveeKaraokeLyricsChanged,
            .eeveeKaraokeOverlayChanged,
            .eeveeKaraokeOptionsChanged,
            UIApplication.didBecomeActiveNotification,
        ]
        observers = names.map { name in
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                self?.refresh()
            }
        }
    }

    deinit {
        observers.forEach { NotificationCenter.default.removeObserver($0) }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        refresh()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        hostingView?.frame = bounds
    }

    private func refresh() {
        guard let container else { return retire() }
        place()
        hadHeight = container.bounds.height > 1
        let active = window != nil
            && !KaraokeOverlayPresenter.isCovering
            && KaraokeInlineCard.isEnabled
            && hadHeight
            && KaraokeOverlayPresenter.isAvailableForCurrentTrack()
        setCustomActive(active)
    }

    /// Spotify dropped the view this one stands in for: give the card back.
    private func retire() {
        updateBackdrop(false)
        if let tap { tap.view?.removeGestureRecognizer(tap) }
        tap = nil
        removeFromSuperview()
    }

    private var cardView: UIView? {
        var ancestor = container?.superview
        while let current = ancestor {
            if NSStringFromClass(type(of: current)).contains("CardView") { return current }
            ancestor = current.superview
        }
        return nil
    }

    private func setCustomActive(_ active: Bool) {
        isHidden = !active
        tap?.isEnabled = active
        if active {
            showContent()
        } else {
            hostingView?.removeFromSuperview()
            hostingView = nil
        }
        updateBackdrop(active)
        guard let container else { return }
        let alpha: CGFloat = active ? 0 : 1
        if container === superview {
            for view in container.subviews where view !== self && view.alpha != alpha { view.alpha = alpha }
        } else if container.alpha != alpha {
            container.alpha = alpha
        }
        if active, superview?.subviews.last !== self { superview?.bringSubviewToFront(self) }
    }

    private func showContent() {
        if hostingView == nil {
            let hosting = UIHostingController(rootView: KaraokeMiniLyricsView())
            hosting.view.backgroundColor = .clear
            hosting.view.frame = bounds
            hosting.view.alpha = 0
            addSubview(hosting.view)
            hostingView = hosting.view
            UIView.animate(withDuration: 0.25) { hosting.view.alpha = 1 }
        }
        if hostingView?.frame != bounds { hostingView?.frame = bounds }
        if tap == nil, let target = cardView ?? container {
            let recognizer = UITapGestureRecognizer(target: self, action: #selector(openFullView))
            recognizer.delegate = self
            recognizer.cancelsTouchesInView = true
            target.addGestureRecognizer(recognizer)
            tap = recognizer
        }
    }

    @objc private func openFullView() {
        KaraokeOverlayPresenter.present()
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        guard otherGestureRecognizer is UITapGestureRecognizer,
              let mine = gestureRecognizer.view, let other = otherGestureRecognizer.view else { return false }
        // Our tap wins over Spotify's own card taps, whether theirs sits on the card, a child, or an ancestor.
        return mine.isDescendant(of: other) || other.isDescendant(of: mine)
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        false
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        !(touch.view is UIControl)
    }

    private func updateBackdrop(_ active: Bool) {
        guard active, let card = cardView else {
            backdropView?.removeFromSuperview()
            backdropView = nil
            savedColors.forEach { $0.view?.backgroundColor = $0.color }
            savedColors = []
            return
        }
        if backdropView == nil {
            let hosting = UIHostingController(rootView: KaraokeMiniBackdrop())
            hosting.view.backgroundColor = .black
            hosting.view.isUserInteractionEnabled = false
            backdropView = hosting.view
        }
        guard let backdrop = backdropView else { return }
        if backdrop.superview !== card { card.insertSubview(backdrop, at: 0) }
        if card.subviews.first !== backdrop { card.sendSubviewToBack(backdrop) }
        if backdrop.frame != card.bounds { backdrop.frame = card.bounds }
        backdrop.layer.cornerRadius = card.layer.cornerRadius
        backdrop.clipsToBounds = true
        for view in card.subviews + (container.map { [$0] } ?? []) where view !== backdrop {
            guard let color = view.backgroundColor, color != .clear else { continue }
            savedColors.append(SavedColor(view: view, color: color))
            view.backgroundColor = .clear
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

func activateKaraokeInlineCard() {
    guard #available(iOS 15.0, *), UserDefaults.customLyricsViewSourceAllowed else { return }
    guard KaraokeInlineCard.isSupported else {
        eeveeLog("[EeveeSpotify][Karaoke] Inline lyrics card skipped: CardContentView missing or not a UIView")
        return
    }
    KaraokeInlineCardGroup().activate()
    eeveeLog("[EeveeSpotify][Karaoke] Inline lyrics card hook active")
}
