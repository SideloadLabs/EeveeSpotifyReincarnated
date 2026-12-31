import UIKit
import SwiftUI

extension Notification.Name {
    /// Posted when the full custom lyrics view starts presenting and after it has closed.
    static let eeveeKaraokeOverlayChanged = Notification.Name("EeveeKaraokeOverlayChanged")
}

/// Presents the custom karaoke lyrics view as a full-screen modal, on top of whatever screen is currently
/// shown — the "overlay" approach.
final class KaraokeOverlayPresenter {
    private static weak var shown: UIViewController?
    private static var presenting = false

    /// Read from UIKit, not kept in a flag: Spotify can dismiss everything it has on screen
    /// (opening a link, for example), and this view goes away without its own button.
    static var isPresented: Bool { presenting || shown?.presentingViewController != nil }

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
        let hosting = UIHostingController(rootView: view)
        hosting.overrideUserInterfaceStyle = .dark
        // Glass needs the player visible behind it; the animated backdrop is opaque.
        let glass = KaraokeGlass.isEnabled
        hosting.modalPresentationStyle = glass ? .overFullScreen : .fullScreen
        hosting.view.backgroundColor = glass ? .clear : .black

        shown = hosting
        presenting = true
        NotificationCenter.default.post(name: .eeveeKaraokeOverlayChanged, object: nil)
        host.present(hosting, animated: true) {
            presenting = false
            // If UIKit did not actually keep the overlay, let the card show its mini view again.
            if shown?.presentingViewController == nil {
                NotificationCenter.default.post(name: .eeveeKaraokeOverlayChanged, object: nil)
            }
        }
    }

    private static func dismissPresented() {
        guard let shown, !shown.isBeingDismissed, let presenter = shown.presentingViewController else { return }
        presenter.dismiss(animated: true) {
            NotificationCenter.default.post(name: .eeveeKaraokeOverlayChanged, object: nil)
        }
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
