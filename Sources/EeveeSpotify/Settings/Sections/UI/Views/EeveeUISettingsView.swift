import SwiftUI
import UIKit

struct EeveeUISettingsView: View {
    var body: some View {
        List {
            // The lyrics color section moved to the lyrics settings
            // (EeveeLyricsSettingsView+lyricsColorSection): colors are
            // a lyrics concern, and the section was unreachable exactly
            // for the official-source setups it also affects.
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
    }
}
