import SwiftUI

extension EeveeLyricsSettingsView {
    /// The cascade's own section (design §4.9): a master toggle, one
    /// toggle per source, and drag-to-reorder over the display rows.
    /// The stored list holds only the participating sources, in
    /// adoption order; the official lyrics are always the base and are
    /// not a row. While the cascade is off the rows are not shown —
    /// the single-source settings below are the ones in effect, and
    /// the two configurations stay visibly separate (U2).
    @ViewBuilder func cascadeSection() -> some View {
        Section {
            Toggle(
                "lyrics_cascade_enabled".localized,
                isOn: $viewModel.lyricsCascade.enabled
            )

            if viewModel.lyricsCascade.enabled {
                ForEach(viewModel.lyricsCascade.displayRows, id: \.self) { source in
                    Toggle(
                        source.description,
                        isOn: Binding(
                            get: { viewModel.lyricsCascade.sources.contains(source) },
                            set: { viewModel.lyricsCascade.setSource(source, included: $0) }
                        )
                    )
                }
                .onMove { offsets, destination in
                    viewModel.lyricsCascade.moveDisplayRows(
                        fromOffsets: offsets, toOffset: destination
                    )
                }
            }
        } header: {
            HStack {
                Text("lyrics_cascade_section".localized)
                Spacer()
                if viewModel.lyricsCascade.enabled {
                    EditButton()
                }
            }
        } footer: {
            Text(
                viewModel.lyricsCascade.enabled
                    ? "lyrics_cascade_enabled_footer".localized
                    : "lyrics_cascade_footer".localized
            )
        }
    }
}
