import Foundation

extension Notification.Name {
    static let eeveeOfflineLyricsFilesChanged = Notification.Name("EeveeOfflineLyricsFilesChanged")
}

/// App-owned sidecar. Audio files and Spotify's databases are never modified here.
final class OfflineLyricsStore {
    static let shared = OfflineLyricsStore(isUsable: isUsableSavedLyrics)

    struct Entry: Codable {
        let version: Int
        let options: LyricsOptions
        /// Spotify's lyrics message, the only part the native lyrics view and database get.
        /// No lines: the provider found an instrumental (the prompts are made when shown).
        let data: Data
        /// JSON of the lyrics Eevee's custom lyrics view shows, made at download as playback makes them.
        /// Kept as bytes so reading an entry never decodes it.
        let karaoke: Data?
        /// What upstream's lyrics header shows for the provider's answer: whether the text
        /// was romanized, and why the selected provider fell back to Genius ("none": it did not).
        let romanized: Bool
        let fallbackReason: String
        /// F4 (cascade design §4.10): version 2 entries only — the mode
        /// fingerprint of the cascade configuration that produced this
        /// result, and the per-component provenance summary (component
        /// name → source storage key, plus an "incomplete" marker when
        /// the download walk was cut short by its budget). Both are
        /// absent from version 1 files, which keep decoding exactly as
        /// before: a v1 entry is one provider's answer, never a
        /// cascade result.
        let cascadeFingerprint: String?
        let provenance: [String: String]?
        /// The recording's ISRC (normalized, see
        /// `LyricsIdentity.normalizedIsrc`) when this version 2 entry
        /// was saved under the recording's ISRC identity key instead
        /// of a track key. The ISRC key is the one identity trusted
        /// with synced lyrics (`LyricsIdentity`), so a result saved
        /// for one track ID serves every track ID of the same
        /// recording. Absent from version 1 files and from
        /// track-keyed cascade entries, which keep decoding exactly
        /// as before.
        let isrc: String?
    }
    struct Revision: Equatable {
        let epoch: UInt64
        let track: UInt64
    }
    struct Summary {
        let tracks: Int
        let files: Int
        let bytes: Int
    }
    private struct FileIndex {
        /// A file's owning track id, or nil for a shared file (an
        /// ISRC-keyed cascade entry): a shared file belongs to a
        /// recording, not to one track, so it counts toward the file
        /// and byte totals but never toward a track's file count,
        /// and a directory scan cannot attribute it to a track.
        private var entries: [String: (id: String?, bytes: Int)] = [:]
        private var filesByTrack: [String: Int] = [:]
        private var bytes = 0

        var summary: Summary { Summary(tracks: filesByTrack.count, files: entries.count, bytes: bytes) }
        var trackIds: [String] { Array(filesByTrack.keys) }
        func names(of ids: Set<String>) -> [String] {
            entries.compactMap { entry in entry.value.id.flatMap { ids.contains($0) ? entry.key : nil } }
        }

        mutating func put(_ name: String, id: String?, bytes length: Int) {
            remove(name)
            entries[name] = (id, length)
            if let id { filesByTrack[id, default: 0] += 1 }
            bytes += length
        }

        mutating func remove(_ name: String) {
            guard let old = entries.removeValue(forKey: name) else { return }
            if let id = old.id {
                let count = filesByTrack[id, default: 1] - 1
                filesByTrack[id] = count == 0 ? nil : count
            }
            bytes -= old.bytes
        }
    }

    private let directory: URL
    private let isUsable: (Entry) -> Bool
    private let lock = NSLock()
    private var epoch: UInt64 = 0
    private var revisions: [String: UInt64] = [:]
    private var contexts: [String: Set<String>]?
    /// Lyrics the user deleted while the music stayed downloaded ("Delete saved lyrics").
    private var suppressed: Set<String>?
    /// Removed downloads. Nothing may recreate their lyrics until the track is seen
    /// downloaded again (library read, audio completion, explicit download).
    private var removedDownloads: Set<String>?
    private var fileIndex: FileIndex?
    private var optionIndex: [String: LyricsOptions] = [:]
    private var missingFiles = Set<String>()
    /// Removed files not deleted yet: read as missing. A save of the same file keeps it.
    private var pendingDeletion = Set<String>()
    /// Removing a large download deletes thousands of files; its caller (main) does not wait.
    private let deletionQueue = DispatchQueue(label: "EeveeSpotify.OfflineLyrics.deletion", qos: .utility)

    private func changed(_ ids: [String]? = nil) {
        // Observers may read the store, so dispatch after releasing its lock.
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: .eeveeOfflineLyricsFilesChanged, object: nil,
                userInfo: ids.map { ["tracks": $0] })
        }
    }

    init(directory: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("EeveeSpotify/OfflineLyrics", isDirectory: true),
         isUsable: @escaping (Entry) -> Bool = { _ in true }) {
        self.directory = directory
        self.isUsable = isUsable
    }

    private func valid(_ id: String) -> Bool {
        !id.isEmpty && id.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0)
        }
    }
    private func url(trackId: String, source: Int) -> URL? {
        guard valid(trackId) else { return nil }
        return directory.appendingPathComponent("\(source)-\(trackId).json", isDirectory: false)
    }
    /// The cascade's dedicated file key (design §4.10, U2): while the
    /// cascade is on, the single-source selection is not in effect, so
    /// a cascade result cannot be keyed by a provider's raw value.
    /// Mode separation is therefore in the file name itself, and the
    /// entry's fingerprint distinguishes configurations within the mode.
    private func cascadeURL(trackId: String) -> URL? {
        guard valid(trackId) else { return nil }
        return directory.appendingPathComponent("cascade-\(trackId).json", isDirectory: false)
    }
    /// The cascade key for a recording rather than a track: a result
    /// saved under the ISRC identity is shared by every track ID of
    /// the recording (`LyricsIdentity` — the ISRC is the one identity
    /// trusted with synced lyrics). `isrc` is the normalized form
    /// (`LyricsIdentity.normalizedIsrc`), hence alphanumeric.
    private func cascadeIsrcURL(isrc: String) -> URL? {
        guard valid(isrc) else { return nil }
        return directory.appendingPathComponent("cascade-isrc-\(isrc).json", isDirectory: false)
    }
    private func currentRevision(_ id: String) -> Revision { Revision(epoch: epoch, track: revisions[id, default: 0]) }
    func revision(trackId: String) -> Revision {
        lock.lock(); defer { lock.unlock() }
        return currentRevision(trackId)
    }
    func isCurrent(_ revision: Revision, trackId: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return currentRevision(trackId) == revision
    }
    /// Cancels old work without deleting previously saved lyrics.
    func invalidatePendingWrites() {
        lock.lock(); defer { lock.unlock() }
        epoch &+= 1
    }

    private func readEntry(_ url: URL) -> Entry? {
        guard !pendingDeletion.contains(url.lastPathComponent), let data = try? Data(contentsOf: url),
              let entry = try? JSONDecoder().decode(Entry.self, from: data),
              entry.version == 1 || entry.version == 2, isUsable(entry) else { return nil }
        return entry
    }

    func entry(trackId: String, source: Int, options: LyricsOptions) -> Entry? {
        lock.lock(); defer { lock.unlock() }
        guard let url = url(trackId: trackId, source: source) else { return nil }
        let key = url.lastPathComponent
        guard let entry = readEntry(url) else {
            optionIndex[key] = nil
            missingFiles.insert(key)
            return nil
        }
        optionIndex[key] = entry.options
        missingFiles.remove(key)
        guard matches(entry.options, options) else { return nil }
        return entry
    }

    /// The saved cascade result for a track (design §4.10): a version 2
    /// entry under the cascade key, made by the configuration whose
    /// fingerprint is `fingerprint`. A version 1 entry is never
    /// returned here — under the cascade it stays what it is (one
    /// provider's answer) and is only a candidate for being replaced
    /// by a version 2 result at the next download.
    func cascadeEntry(trackId: String, options: LyricsOptions, fingerprint: String) -> Entry? {
        cascadeEntry(trackId: trackId, isrc: nil, options: options, fingerprint: fingerprint)
    }

    /// The saved cascade result for a track whose recording's ISRC is
    /// known (design §4.10, ISRC identity): the entry saved under the
    /// recording's ISRC key is preferred — it is the confirmed result
    /// for the recording, whichever track ID saved it — and the
    /// track-keyed entry is the fallback, read exactly as before.
    /// The configuration fingerprint stays a separate axis: an entry
    /// made under another configuration is never served, under
    /// either key.
    ///
    /// The shared file outlives any one track's own file, so the
    /// per-track guards the track file's deletion used to enforce
    /// are checked here instead: lyrics the user deleted for THIS
    /// track, or a track whose download was removed, are never
    /// served through the recording's key. The entry must also
    /// record the very ISRC it is filed under — a file whose
    /// contents disagree with its key is not served, so a wrong
    /// association can never surface as another recording's lyrics.
    func cascadeEntry(trackId: String, isrc: String?, options: LyricsOptions, fingerprint: String) -> Entry? {
        lock.lock(); defer { lock.unlock() }
        if let isrc = LyricsIdentity.normalizedIsrc(isrc), let url = cascadeIsrcURL(isrc: isrc) {
            loadSuppressed()
            if !suppressed!.contains(trackId), !removedDownloads!.contains(trackId),
               let entry = readCascadeEntry(url, options: options, fingerprint: fingerprint),
               entry.isrc == isrc {
                return entry
            }
        }
        guard let url = cascadeURL(trackId: trackId) else { return nil }
        return readCascadeEntry(url, options: options, fingerprint: fingerprint)
    }

    private func readCascadeEntry(_ url: URL, options: LyricsOptions, fingerprint: String) -> Entry? {
        let key = url.lastPathComponent
        guard let entry = readEntry(url) else {
            optionIndex[key] = nil
            missingFiles.insert(key)
            return nil
        }
        optionIndex[key] = entry.options
        missingFiles.remove(key)
        guard entry.version == 2, entry.cascadeFingerprint == fingerprint,
              matches(entry.options, options) else { return nil }
        return entry
    }

    /// Newest saved text from one of `sources` (another provider), whatever its
    /// options. Shown offline only until the selected provider's text is saved.
    func fallbackEntry(trackId: String, sources: [Int]) -> Entry? {
        lock.lock(); defer { lock.unlock() }
        var best: (date: Date, entry: Entry)?
        for source in sources {
            guard let url = url(trackId: trackId, source: source),
                  let entry = readEntry(url) else { continue }
            let date = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            if best == nil || date > best!.date { best = (date, entry) }
        }
        return best?.entry
    }

    private func matches(_ saved: LyricsOptions, _ requested: LyricsOptions) -> Bool {
        saved.romanization == requested.romanization && saved.lrclibUrl == requested.lrclibUrl && saved.geniusFallback == requested.geniusFallback
    }
    /// Cache only settings metadata for button state, not another copy of all lyrics.
    /// Subsequent progress updates don't reread/decode the entire song library.
    func missingTrackIds(_ ids: [String], source: Int, options: LyricsOptions) -> [String] {
        lock.lock(); defer { lock.unlock() }
        return ids.filter { id in
            guard valid(id) else { return false }
            // Check the in-memory index before constructing a Foundation URL.
            // URL.appendingPathComponent without a directory hint can lstat even
            // when no lyrics file needs to be read (the build020 watchdog stack).
            let key = "\(source)-\(id).json"
            if let saved = optionIndex[key] { return !matches(saved, options) }
            if missingFiles.contains(key) { return true }
            guard let file = url(trackId: id, source: source) else { return false }
            guard let entry = readEntry(file) else {
                // All app writes clear this cached miss; progress refreshes
                // must not reopen thousands of missing files on the main queue.
                missingFiles.insert(key)
                return true
            }
            optionIndex[key] = entry.options
            return !matches(entry.options, options)
        }
    }

    @discardableResult
    func save(trackId: String, source: Int, options: LyricsOptions, data: Data, karaoke: Data? = nil,
              romanized: Bool = false, fallbackReason: String = "none", revision: Revision? = nil) throws -> Bool {
        lock.lock(); defer { lock.unlock() }
        loadSuppressed()
        guard let url = url(trackId: trackId, source: source), !suppressed!.contains(trackId), !removedDownloads!.contains(trackId),
              revision == nil || currentRevision(trackId) == revision else { return false }
        try prepareDirectory()
        let entry = Entry(version: 1, options: options, data: data, karaoke: karaoke,
                          romanized: romanized, fallbackReason: fallbackReason,
                          cascadeFingerprint: nil, provenance: nil, isrc: nil)
        let encoded = try JSONEncoder().encode(entry)
        try encoded.write(to: url, options: .atomic)
        pendingDeletion.remove(url.lastPathComponent)
        fileIndex?.put(url.lastPathComponent, id: trackId, bytes: encoded.count)
        optionIndex[url.lastPathComponent] = options
        missingFiles.remove(url.lastPathComponent)
        changed([trackId])
        return true
    }

    /// Saves a cascade result as a version 2 entry under the cascade
    /// key (design §4.10). The payload channels are the same as a
    /// version 1 entry's — the confirmed merge in `data`, the custom
    /// view's lyrics in `karaoke` — with the producing configuration's
    /// fingerprint and the component provenance added.
    ///
    /// When the recording's ISRC is known, the entry is filed under
    /// the ISRC identity key instead of the track key, so every
    /// track ID of the recording shares this one confirmed result.
    /// The per-track guards (suppression, removed downloads, the
    /// revision) still key on `trackId` — the track whose work this
    /// save is. A track-keyed entry for the same track is left in
    /// place: migration is lazy, the ISRC entry is preferred on read
    /// from now on, and the old file is never deleted on the say-so
    /// of a replacement that has not itself been confirmed readable.
    @discardableResult
    func saveCascade(trackId: String, isrc: String? = nil, options: LyricsOptions, data: Data, karaoke: Data? = nil,
                     romanized: Bool = false, fallbackReason: String = "none",
                     cascadeFingerprint: String, provenance: [String: String],
                     revision: Revision? = nil) throws -> Bool {
        lock.lock(); defer { lock.unlock() }
        loadSuppressed()
        let normalizedIsrc = LyricsIdentity.normalizedIsrc(isrc)
        guard let url = normalizedIsrc.flatMap({ cascadeIsrcURL(isrc: $0) }) ?? cascadeURL(trackId: trackId),
              !suppressed!.contains(trackId), !removedDownloads!.contains(trackId),
              revision == nil || currentRevision(trackId) == revision else { return false }
        try prepareDirectory()
        let entry = Entry(version: 2, options: options, data: data, karaoke: karaoke,
                          romanized: romanized, fallbackReason: fallbackReason,
                          cascadeFingerprint: cascadeFingerprint, provenance: provenance,
                          isrc: normalizedIsrc)
        let encoded = try JSONEncoder().encode(entry)
        try encoded.write(to: url, options: .atomic)
        pendingDeletion.remove(url.lastPathComponent)
        fileIndex?.put(url.lastPathComponent, id: trackId, bytes: encoded.count)
        optionIndex[url.lastPathComponent] = options
        missingFiles.remove(url.lastPathComponent)
        changed([trackId])
        return true
    }

    private func prepareDirectory() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var folder = directory
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? folder.setResourceValues(values)
    }
    private func readIds(_ name: String) -> Set<String> {
        let data = try? Data(contentsOf: directory.appendingPathComponent(name))
        return Set((data.flatMap { try? JSONDecoder().decode([String].self, from: $0) } ?? []).filter(valid))
    }
    private func writeIds(_ ids: Set<String>?, _ name: String) throws {
        try prepareDirectory()
        try JSONEncoder().encode((ids ?? []).sorted()).write(to: directory.appendingPathComponent(name), options: .atomic)
    }
    private func loadSuppressed() {
        if suppressed == nil { suppressed = readIds("deleted.json") }
        if removedDownloads == nil { removedDownloads = readIds("removed.json") }
    }
    private func saveSuppressed() throws {
        try writeIds(suppressed, "deleted.json")
        try writeIds(removedDownloads, "removed.json")
    }
    /// Automatic recovery must not undo Delete saved lyrics, even after relaunch, nor
    /// recreate a removed download. Read on the statistics worker, never on main.
    func automaticallyRetryableTrackIds(_ ids: [String]) -> [String] {
        lock.lock(); defer { lock.unlock() }
        loadSuppressed()
        return ids.filter { valid($0) && !suppressed!.contains($0) && !removedDownloads!.contains($0) }
    }
    /// A real new music download or explicit backfill may save the text again.
    /// Merely reopening a deleted song's online lyrics may not recreate its file.
    func allowDownloads(trackIds: [String]) throws {
        lock.lock(); defer { lock.unlock() }
        loadSuppressed()
        let ids = trackIds.filter(valid)
        let before = (suppressed!, removedDownloads!)
        suppressed!.subtract(ids)
        removedDownloads!.subtract(ids)
        if before != (suppressed!, removedDownloads!) { try saveSuppressed() }
    }
    /// Spotify reports these tracks downloaded, so a removed download came back.
    /// Lyrics the user deleted while the music stayed downloaded remain deleted.
    func downloadsSeen(trackIds: [String]) throws {
        lock.lock(); defer { lock.unlock() }
        loadSuppressed()
        let before = removedDownloads!
        removedDownloads!.subtract(trackIds.filter(valid))
        if before != removedDownloads! { try saveSuppressed() }
    }

    private func loadContexts() {
        guard contexts == nil else { return }
        let data = try? Data(contentsOf: directory.appendingPathComponent("contexts.json"))
        let decoded = data.flatMap { try? JSONDecoder().decode([String: [String]].self, from: $0) } ?? [:]
        contexts = decoded.mapValues { Set($0.filter(valid)) }
    }
    private func saveContexts() throws {
        try prepareDirectory()
        try JSONEncoder().encode((contexts ?? [:]).mapValues { $0.sorted() })
            .write(to: directory.appendingPathComponent("contexts.json"), options: .atomic)
    }
    /// Remember membership while it is available, so deletion works without a network.
    func remember(context: String, trackIds: [String]) throws {
        try remember(contexts: [context: trackIds])
    }

    func remember(contexts memberships: [String: [String]]) throws {
        lock.lock(); defer { lock.unlock() }
        loadContexts()
        var dirty = false
        for (context, trackIds) in memberships where context.hasPrefix("spotify:album:") || context.hasPrefix("spotify:playlist:") {
            let ids = trackIds.filter(valid)
            let previous = contexts?[context]?.count ?? 0
            contexts![context, default: []].formUnion(ids)
            if contexts?[context]?.count != previous { dirty = true }
        }
        if dirty {
            do { try saveContexts() }
            catch { contexts = nil; throw error }
        }
    }
    func tracks(in context: String) -> [String] {
        lock.lock(); defer { lock.unlock() }
        loadContexts()
        return Array(contexts?[context] ?? [])
    }
    /// Every saved-lyrics file, with the track id it belongs to —
    /// or nil for an ISRC-keyed cascade file, which belongs to a
    /// recording: a directory scan cannot attribute it to one
    /// track, so listings and per-track removal treat it as shared
    /// (it still counts as a saved file, and `removeAll` clears it
    /// with the whole directory).
    private func lyricFiles() -> [(url: URL, id: String?)] {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return files.compactMap { file in
            guard file.pathExtension == "json", !pendingDeletion.contains(file.lastPathComponent) else { return nil }
            let stem = file.deletingPathExtension().lastPathComponent
            // Cascade results live under their own key (design §4.10);
            // they are saved lyrics like any other file here, so
            // summaries, listings and removal cover them too.
            if stem.hasPrefix("cascade-isrc-") {
                let isrc = String(stem.dropFirst("cascade-isrc-".count))
                return valid(isrc) ? (file, nil) : nil
            }
            if stem.hasPrefix("cascade-") {
                let id = String(stem.dropFirst("cascade-".count))
                return valid(id) ? (file, id) : nil
            }
            guard let dash = stem.firstIndex(of: "-") else { return nil }
            guard Int(stem[..<dash]) != nil else { return nil }
            let id = String(stem[stem.index(after: dash)...])
            return valid(id) ? (file, id) : nil
        }
    }
    func summary() -> Summary {
        lock.lock(); defer { lock.unlock() }
        if fileIndex == nil {
            var index = FileIndex()
            for file in lyricFiles() {
                let bytes = (try? file.url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                index.put(file.url.lastPathComponent, id: file.id, bytes: bytes)
            }
            fileIndex = index
        }
        return fileIndex!.summary
    }
    /// Whether `source` has a saved file for the track, without reading it.
    func hasFile(trackId: String, source: Int) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard let url = url(trackId: trackId, source: source), !pendingDeletion.contains(url.lastPathComponent) else { return false }
        return FileManager.default.fileExists(atPath: url.path)
    }
    /// Whether a cascade result file exists for the track, without reading it.
    func hasCascadeFile(trackId: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard let url = cascadeURL(trackId: trackId), !pendingDeletion.contains(url.lastPathComponent) else { return false }
        return FileManager.default.fileExists(atPath: url.path)
    }
    func savedTrackIds() -> [String] {
        lock.lock(); defer { lock.unlock() }
        // Only this store writes the folder, so a built index is the folder's content.
        if let fileIndex { return fileIndex.trackIds }
        return Array(Set(lyricFiles().compactMap(\.id)))
    }
    func remove(trackIds: [String]) throws {
        lock.lock(); defer { lock.unlock() }
        defer { changed(trackIds) }
        let ids = Set(trackIds.filter(valid))
        // Revisions change even if no file exists: queued/in-flight work must not recreate it.
        for id in ids { revisions[id, default: 0] &+= 1 }
        loadSuppressed()
        removedDownloads!.formUnion(ids)
        var failure: Error?
        // Removing a few tracks must not list thousands of files while the lock is held.
        let files = fileIndex.map { index in
            index.names(of: ids).map { (url: directory.appendingPathComponent($0, isDirectory: false), id: "") }
        } ?? lyricFiles().filter { $0.id.map(ids.contains) ?? false }
            .map { (url: $0.url, id: "") }
        for file in files {
            let name = file.url.lastPathComponent
            pendingDeletion.insert(name)
            fileIndex?.remove(name)
            optionIndex[name] = nil
            missingFiles.insert(name)
        }
        if !files.isEmpty {
            deletionQueue.async { [self] in
                for file in files {
                    let name = file.url.lastPathComponent
                    lock.lock()
                    // A file that cannot be deleted stays hidden until a save replaces it.
                    if pendingDeletion.contains(name) {
                        do { try FileManager.default.removeItem(at: file.url); pendingDeletion.remove(name) }
                        catch CocoaError.fileNoSuchFile { pendingDeletion.remove(name) }
                        catch {}
                    }
                    lock.unlock()
                }
            }
        }
        loadContexts()
        for key in Array(contexts!.keys) {
            contexts![key]?.subtract(ids)
            if contexts![key]?.isEmpty == true { contexts![key] = nil }
        }
        do { try saveContexts(); try saveSuppressed() } catch { failure = error }
        if let failure { throw failure }
    }
    func removeAll(additionallySuppressing trackIds: [String] = []) throws {
        lock.lock(); defer { lock.unlock() }
        defer { changed() }
        loadSuppressed()
        suppressed!.formUnion(lyricFiles().compactMap(\.id))
        suppressed!.formUnion(trackIds.filter(valid))
        epoch &+= 1
        contexts = [:]
        fileIndex = nil
        optionIndex = [:]
        missingFiles = []
        pendingDeletion = []
        if FileManager.default.fileExists(atPath: directory.path) {
            try FileManager.default.removeItem(at: directory)
        }
        try saveSuppressed()
    }
}
