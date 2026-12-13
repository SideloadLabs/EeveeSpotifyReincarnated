import SwiftUI
import UIKit

struct EeveeUISettingsView: View {
    @State var lyricsColors: LyricsColorOptions = UserDefaults.lyricsColors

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
        }
    }
}
