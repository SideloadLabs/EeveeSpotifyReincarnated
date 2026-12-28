import SwiftUI
import UniformTypeIdentifiers

private struct BackupDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    let data: Data

    init(data: Data) { self.data = data }

    init(configuration: ReadConfiguration) throws {
        guard let contents = configuration.file.regularFileContents else { throw CocoaError(.fileReadCorruptFile) }
        data = contents
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

struct SettingsBackupSection: View {
    private static let backup = SettingsBackup(encodedOptions: [
        "experimentsOptions": ExperimentsOptions.self, "sponsorBlockOptions": SponsorBlockOptions.self,
        "lyricsOptions": LyricsOptions.self, "lyricsColors": LyricsColorOptions.self, "karaokeOptions": KaraokeOptions.self,
        "lyricsCascade": LyricsCascadeOptions.self,
        "lyricsTimingOffsets": LyricsTimingOffsets.self, "lyricsTimingEnabled": Bool.self,
        "eeveeEqualizerOptions": EqualizerOptions.self, "eeveeEqualizerUserPresets": [EqualizerUserPreset].self,
        "eeveeHeadphoneCorrections": [String: HeadphoneCorrection].self, "eeveeSpeedPitchOptions": SpeedPitchOptions.self,
        "eeveePlayerExtrasOptions": PlayerExtrasOptions.self, "eeveeArtistHidden": [ArtistPart].self,
        "eeveeHomeHidden": [HomePart].self, "eeveeHomeGradient": HomeGradientOptions.self,
        "eeveeHomeHiddenShelfTitles": [String].self, "eeveeHomeRecommendationsHidden": Bool.self,
        "eeveeHomeEpisodeCarouselsHidden": Bool.self, "eeveeLiquidGlassOptions": LiquidGlassOptions.self,
        "eeveeTabBarOptions": TabBarOptions.self, "eeveeNowPlayingBarOptions": NowPlayingBarOptions.self,
        "eeveePlayerOptions": PlayerOptions.self, "eeveePlaylistOptions": PlaylistOptions.self
    ])

    @State private var document: BackupDocument?
    @State private var exporting = false
    @State private var importing = false

    private func report(_ message: String) {
        PopUpHelper.showPopUp(message: message, buttonText: "no_debug_log_found_ok".localized)
    }

    private func reportError(_ error: Error) {
        if (error as NSError).domain == NSCocoaErrorDomain,
           (error as NSError).code == NSUserCancelledError { return }
        report("\("settings_backup_error".localized) \(error.localizedDescription)")
    }

    var body: some View {
        Section(header: Text("settings_backup".localized), footer: Text("settings_backup_footer".localized)) {
            Button {
                do {
                    document = try BackupDocument(data: Self.backup.export(from: .standard))
                    exporting = true
                } catch { reportError(error) }
            } label: {
                SettingsLabel(title: "settings_export".localized, icon: "square.and.arrow.up", color: .blue)
            }
            .fileExporter(isPresented: $exporting, document: document, contentType: .json, defaultFilename: "EeveeSpotify-settings") { result in
                document = nil
                if case .failure(let error) = result { reportError(error) }
            }

            Button { importing = true } label: {
                SettingsLabel(title: "settings_import".localized, icon: "square.and.arrow.down", color: .green)
            }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.json]) { result in
                do {
                    let url = try result.get()
                    let scoped = url.startAccessingSecurityScopedResource()
                    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                    let data = try Data(contentsOf: url)
                    let settings = try Self.backup.decode(data)
                    confirmDestructive(title: "settings_import".localized, message: "settings_import_confirm".localized,
                                       confirm: "settings_import".localized) {
                        EeveeAppIconPickerView.restoreSelection(settings.iconName) { error in
                            if let error { reportError(error); return }
                            settings.apply(to: .standard)
                            Theme.applyAppearanceMode(UserDefaults.appearanceMode, animated: true)
                            // A restore bypasses the lyrics settings
                            // view model's change observers, so run the
                            // same wholesale invalidation explicitly:
                            // restored cascade/source settings must not
                            // leave jobs or cached lyrics from the old
                            // configuration alive (audit S1).
                            invalidateLyricsForSourceChange()
                            report("settings_import_done".localized)
                        }
                    }
                } catch { reportError(error) }
            }
        }
    }
}
