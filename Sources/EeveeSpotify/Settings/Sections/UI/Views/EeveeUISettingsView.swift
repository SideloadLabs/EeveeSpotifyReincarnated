import SwiftUI
import UIKit

struct EeveeUISettingsView: View {
    @State var lyricsColors: LyricsColorOptions = UserDefaults.lyricsColors
    @State private var restartPromptShown = false
    @State private var restartPromptWork: DispatchWorkItem?

    var body: some View {
        List {
            // The lyrics colors live here again (they started here,
            // gated on a replacing source; the gate is not coming
            // back — the section below is always shown).
            lyricsColorSection()

            Section {
                Toggle(
                    "dark_popups".localized,
                    isOn: Binding<Bool>(
                        get: { UserDefaults.darkPopUps },
                        set: { UserDefaults.darkPopUps = $0 }
                    )
                )
            }

            SpacerView()
        }

        .eeveeSettingsStyle()
        .onChange(of: lyricsColors) {
            UserDefaults.lyricsColors = $0
            // Apply to what is already loaded/on screen, not only
            // to the next fetch: visible surfaces re-tint now.
            invalidateLyricsForColorChange()
            // Spotify keeps its own copy of the lyrics payloads it
            // already loaded, so a color change is only used
            // everywhere after a restart (user request 2026-12-14:
            // ask for the restart when the colors change). The
            // prompt is debounced — a color picker drag fires this
            // continuously — and shown once per visit.
            guard !restartPromptShown else { return }
            restartPromptWork?.cancel()
            let work = DispatchWorkItem {
                restartPromptShown = true
                PopUpHelper.showPopUp(
                    message: "lyrics_colors_restart_popup".localized,
                    buttonText: "restart_now".localized,
                    secondButtonText: "restart_later".localized,
                    onPrimaryClick: { exitApplication() }
                )
            }
            restartPromptWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: work)
        }
    }
}
