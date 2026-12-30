import Orion
import SwiftUI
import UIKit

struct KaraokeInlineCardGroup: HookGroup {}
struct KaraokeNativeFullscreenViewGroup: HookGroup {}
struct KaraokeNativeFullscreenControllerGroup: HookGroup {}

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

    /// Native card controls that only ask for the full lyrics page. A tap on one of these opens the custom
    /// view instead; share/menu/header controls stay native.
    static func isExpandControl(_ touched: UIView) -> Bool {
        var view: UIView? = touched
        while let current = view {
            let name = NSStringFromClass(type(of: current))
            if name.contains("ShowLyrics") || name.contains("ShowFullscreen") || name.contains("FullscreenButton") {
                return true
            }
            // Labels and identifiers belong to the tapped control itself, not to a parent card that
            // happens to describe its lyrics button. Checking parents would swallow the share button.
            if current === touched || current is UIControl {
                let identifier = current.accessibilityIdentifier?.lowercased() ?? ""
                let label = current.accessibilityLabel?.lowercased() ?? ""
                if identifier.contains("expand") || identifier.contains("fullscreen") || identifier.contains("showlyrics") {
                    return true
                }
                if label.contains("show lyrics") || label.contains("expand lyrics") || label.contains("fullscreen")
                    || label.contains("vergrößern") || label.contains("vollbild") {
                    return true
                }
            }
            view = current.superview
        }
        return false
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
            host.place()
        } else if KaraokeInlineCard.isEnabled {
            // The setting may have been switched on after the card first appeared.
            attach(to: container)
        }
    }

    private var lastLoggedFrame = CGRect.null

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
        let active = window != nil
            && !KaraokeOverlayPresenter.isCovering
            && KaraokeInlineCard.isEnabled
            && container.bounds.height > 1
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
        guard let touched = touch.view else { return true }
        // Controls keep their own action (share, menu, ...), except the card's fullscreen button.
        var control: UIView? = touched
        while let current = control, !(current is UIControl) { control = current.superview }
        return control == nil || KaraokeInlineCard.isExpandControl(touched)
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

// MARK: - Native fullscreen fallback

/// Spotify's own lyrics fullscreen can still be opened by controls that cannot be intercepted on the card
/// (a chevron/button in Spotify-owned headers, for example). Catch that page as it appears, close it before
/// the user sees it, and open the custom view instead. If custom lyrics are not available, leave it alone.
enum KaraokeNativeFullscreen {
    private static let viewNames = [
        "_TtC32Lyrics_FullscreenElementPageImpl14FullscreenView",
        "Lyrics_FullscreenElementPageImpl.FullscreenView",
    ]
    private static let controllerNames = [
        "_TtC32Lyrics_FullscreenElementPageImpl31FullscreenElementViewController",
        "Lyrics_FullscreenElementPageImpl.FullscreenElementViewController",
    ]
    private static var resolvedViewName: String?
    private static var resolvedControllerName: String?

    /// Resolve through the class-list scan: Swift classes can be missing from NSClassFromString at tweak init,
    /// and Spotify has used both the mangled and the module-qualified runtime name for them.
    static var viewName: String {
        if let resolvedViewName { return resolvedViewName }
        let name = viewNames.first { findTweakClass($0) != nil } ?? viewNames[0]
        resolvedViewName = name
        return name
    }

    static var controllerName: String {
        if let resolvedControllerName { return resolvedControllerName }
        let name = controllerNames.first { findTweakClass($0) != nil } ?? controllerNames[0]
        resolvedControllerName = name
        return name
    }

    private static weak var handlingView: UIView?
    private static weak var handlingPage: UIViewController?
    private static weak var pendingPage: UIViewController?
    private static weak var pendingPollView: UIView?
    private static weak var pendingPollPage: UIViewController?

    /// True when the two views are the same view or one contains the other. The view hook and the controller
    /// hook see the fullscreen from different levels of the hierarchy; both refer to one presentation.
    private static func sameViewTree(_ lhs: UIView?, _ rhs: UIView?) -> Bool {
        guard let lhs, let rhs else { return false }
        return lhs === rhs || lhs.isDescendant(of: rhs) || rhs.isDescendant(of: lhs)
    }

    static var shouldConsider: Bool {
        guard #available(iOS 15.0, *) else { return false }
        let options = UserDefaults.karaokeOptions
        return options.enabled && UserDefaults.customLyricsViewSourceAllowed
    }

    static func redirect(from view: UIView, page: UIViewController?, attemptsLeft: Int = 10) {
        guard #available(iOS 15.0, *), shouldConsider else { return }
        if let page, handlingPage == nil, pendingPage == nil { pendingPage = page }

        // The custom lyrics may still be arriving for a freshly opened card. Try briefly, without hiding the
        // native page, then let Spotify's page stay if no custom lyrics show up.
        guard KaraokeOverlayPresenter.isAvailableForCurrentTrack() else {
            guard attemptsLeft > 0 else {
                if sameViewTree(pendingPollView, view) {
                    pendingPollView = nil
                    pendingPollPage = nil
                }
                return
            }
            if sameViewTree(pendingPollView, view) {
                if let page { pendingPollPage = page }
                return
            }
            pendingPollView = view
            pendingPollPage = page
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                let carriedPage = pendingPollPage
                if sameViewTree(pendingPollView, view) {
                    pendingPollView = nil
                    pendingPollPage = nil
                }
                // The user closed Spotify's page while we were waiting for lyrics.
                guard view.window != nil else { return }
                redirect(from: view, page: page ?? carriedPage, attemptsLeft: attemptsLeft - 1)
            }
            return
        }

        // Both hooks can fire for the same presentation; only the first one handles it.
        if sameViewTree(handlingView, view) || (page != nil && handlingPage === page) {
            if let page { pendingPage = page }
            return
        }
        handlingView = view
        handlingPage = page ?? pendingPage
        pendingPage = handlingPage
        pendingPollView = nil
        pendingPollPage = nil
        view.isHidden = true
        view.alpha = 0
        writeDebugLog("[Karaoke] native fullscreen intercepted; opening custom lyrics view")

        // Let the presentation transition finish before closing it; closing mid-transition can leave UIKit
        // with a half-dismissed controller that refuses to present the custom view.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            guard shouldConsider, KaraokeOverlayPresenter.isAvailableForCurrentTrack() else {
                view.isHidden = false
                view.alpha = 1
                handlingView = nil
                handlingPage = nil
                pendingPage = nil
                return
            }
            let targetPage: UIViewController? = page ?? pendingPage ?? pageContaining(view)
            closeNative(targetPage) {
                KaraokeOverlayPresenter.presentWhenReady()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                    handlingView = nil
                    handlingPage = nil
                    pendingPage = nil
                }
            }
        }
    }

    private static func pageContaining(_ view: UIView) -> UIViewController? {
        var responder: UIResponder? = view
        var fallback: UIViewController?
        while let current = responder {
            if let controller = current as? UIViewController {
                let name = NSStringFromClass(type(of: controller))
                if name.contains("Fullscreen") && name.contains("Lyrics") { return controller }
                if name.contains("Lyrics") { fallback = controller }
            }
            responder = current.next
        }
        return fallback
    }

    private static func closeNative(_ page: UIViewController?, completion: @escaping () -> Void) {
        guard let page else { completion(); return }

        if let navigation = page.navigationController,
           navigation.topViewController === page, navigation.viewControllers.count > 1 {
            navigation.popViewController(animated: false)
            DispatchQueue.main.async(execute: completion)
            return
        }
        if page.parent == nil, let presenter = page.presentingViewController {
            presenter.dismiss(animated: false, completion: completion)
            return
        }
        if let navigation = page.navigationController,
           navigation.parent == nil, navigation.presentingViewController != nil {
            navigation.presentingViewController?.dismiss(animated: false, completion: completion)
            return
        }

        // The page can live inside a custom container controller rather than a plain modal/nav stack.
        // Close the outermost controller of that container when it is a presented page, never the root.
        var outer: UIViewController? = page
        while let parent = outer?.parent { outer = parent }
        if let outer, outer !== WindowHelper.shared.rootViewController {
            if let navigation = outer.navigationController,
               navigation.topViewController === outer, navigation.viewControllers.count > 1 {
                navigation.popViewController(animated: false)
                DispatchQueue.main.async(execute: completion)
                return
            }
            if outer.parent == nil, let presenter = outer.presentingViewController {
                presenter.dismiss(animated: false, completion: completion)
                return
            }
        }

        // Unknown presentation shape: the native page stays hidden and the custom view opens above it.
        writeDebugLog("[Karaoke] native fullscreen could not be dismissed; covering it with the custom view")
        completion()
    }
}

class KaraokeNativeFullscreenViewHook: ClassHook<UIView> {
    typealias Group = KaraokeNativeFullscreenViewGroup
    static let targetName = KaraokeNativeFullscreen.viewName

    func didMoveToWindow() {
        orig.didMoveToWindow()
        if #available(iOS 15.0, *), target.window != nil, KaraokeNativeFullscreen.shouldConsider {
            KaraokeNativeFullscreen.redirect(from: target, page: nil)
        }
    }
}

class KaraokeNativeFullscreenControllerHook: ClassHook<UIViewController> {
    typealias Group = KaraokeNativeFullscreenControllerGroup
    static let targetName = KaraokeNativeFullscreen.controllerName

    func viewWillAppear(_ animated: Bool) {
        if #available(iOS 15.0, *), KaraokeNativeFullscreen.shouldConsider, let view = target.viewIfLoaded {
            KaraokeNativeFullscreen.redirect(from: view, page: target)
        }
        orig.viewWillAppear(animated)
    }
}

func activateKaraokeInlineCard() {
    guard #available(iOS 15.0, *), UserDefaults.customLyricsViewSourceAllowed else { return }

    if KaraokeInlineCard.isSupported {
        KaraokeInlineCardGroup().activate()
        eeveeLog("[EeveeSpotify][Karaoke] Inline lyrics card hook active")
    } else {
        eeveeLog("[EeveeSpotify][Karaoke] Inline lyrics card skipped: CardContentView missing or not a UIView")
    }

    var redirectsFullscreen = false
    if let cls = findTweakClass(KaraokeNativeFullscreen.viewName), cls is UIView.Type {
        KaraokeNativeFullscreenViewGroup().activate()
        redirectsFullscreen = true
    }
    if findTweakClass(KaraokeNativeFullscreen.controllerName) != nil {
        KaraokeNativeFullscreenControllerGroup().activate()
        redirectsFullscreen = true
    }
    if redirectsFullscreen {
        eeveeLog("[EeveeSpotify][Karaoke] Native fullscreen redirect active")
    } else {
        eeveeLog("[EeveeSpotify][Karaoke] Native fullscreen redirect skipped: lyrics fullscreen classes missing")
    }
}
