import UIKit
import SwiftUI

extension Notification.Name {
    /// Posted when the full custom lyrics view opens, starts closing and has closed.
    static let eeveeKaraokeOverlayChanged = Notification.Name("EeveeKaraokeOverlayChanged")
}

/// Presents the custom karaoke lyrics view as a full-screen modal, on top of whatever screen is currently
/// shown — the "overlay" approach.
final class KaraokeOverlayPresenter {
    private static weak var shown: UIViewController?

    /// Read from UIKit, not kept in a flag: Spotify can dismiss everything it has on screen
    /// (opening a link, for example), and this view goes away without its own button.
    static var isPresented: Bool { shown?.presentingViewController != nil }

    /// False from the moment it starts closing, so what is under it is ready when it shows again.
    static var isCovering: Bool { isPresented && shown?.isBeingDismissed != true }

    private static var isEnabled: Bool {
        guard #available(iOS 15.0, *) else { return false }
        return UserDefaults.karaokeOptions.enabled && UserDefaults.customLyricsViewSourceAllowed
    }

    static func present() {
        guard !isPresented else { return }
        guard isEnabled else {
            writeDebugLog("[Karaoke] present() skipped: custom lyrics view disabled in settings or unsupported by the lyrics source")
            return
        }
        guard #available(iOS 15.0, *) else {
            writeDebugLog("[Karaoke] present() skipped: requires iOS 15+")
            return
        }
        guard let host = topVC(), host.presentedViewController == nil,
              !host.isBeingPresented, !host.isBeingDismissed,
              host.viewIfLoaded?.window != nil else {
            writeDebugLog("[Karaoke] present() skipped: no ready top view controller found")
            return
        }
        guard let trackId = KaraokePlaybackTracker.shared.currentTrackId(),
              let lyrics = KaraokeLyricsStore.shared.lyrics(forTrackId: trackId) else {
            writeDebugLog("[Karaoke] present() called but no karaoke (Syllable) data available for current track")
            return
        }

        let view = KaraokeLyricsView(trackId: trackId, lyrics: lyrics, onDismiss: {
            KaraokeOverlayPresenter.dismissPresented()
        })
        let hosting = KaraokeOverlayController(rootView: view)
        hosting.overrideUserInterfaceStyle = .dark
        // Glass needs the player visible behind it; the animated backdrop is opaque.
        let glass = KaraokeGlass.isEnabled
        hosting.modalPresentationStyle = glass ? .overFullScreen : .fullScreen
        hosting.view.backgroundColor = glass ? .clear : .black

        shown = hosting
        host.present(hosting, animated: true)
        // After present(), so isCovering already tells whether UIKit took the view.
        NotificationCenter.default.post(name: .eeveeKaraokeOverlayChanged, object: nil)
    }

    private static func dismissPresented() {
        guard let shown, !shown.isBeingDismissed else { return }
        shown.presentingViewController?.dismiss(animated: true)
    }

    /// True if karaoke data exists for the current track — callers (e.g. whatever decides whether to show a
    /// "Karaoke" button at all) should check this rather than always presenting and risking a no-op.
    static func isAvailableForCurrentTrack() -> Bool {
        guard isEnabled else { return false }
        guard let trackId = KaraokePlaybackTracker.shared.currentTrackId() else { return false }
        return KaraokeLyricsStore.shared.lyrics(forTrackId: trackId) != nil
    }

    /// Walks from WindowHelper's root view controller (resolved fresh on every access, so a rebuilt scene is
    /// picked up) down to whatever's actually topmost right now.
    private static func topVC() -> UIViewController? {
        guard var top = WindowHelper.shared.rootViewController else {
            return nil
        }
        while let presented = top.presentedViewController, !presented.isBeingDismissed {
            top = presented
        }
        return top
    }
}

/// Tells the card under it when it closes, whoever closes it: with glass that card never leaves the
/// window, so nothing else would make it show its mini view again.
@available(iOS 15.0, *)
private final class KaraokeOverlayController: UIHostingController<KaraokeLyricsView> {
    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        NotificationCenter.default.post(name: .eeveeKaraokeOverlayChanged, object: nil)
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        NotificationCenter.default.post(name: .eeveeKaraokeOverlayChanged, object: nil)
    }
}
