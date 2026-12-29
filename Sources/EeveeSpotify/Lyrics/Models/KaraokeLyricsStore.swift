import Foundation

/// Holds karaoke (per-syllable) lyrics, keyed by Spotify track ID —
/// the bridge between the existing LyricsRepository protocol (which
/// only returns flattened LyricsDto, matching Spotify's native
/// line-only protobuf schema) and the custom karaoke overlay view,
/// which needs the richer per-syllable timing that LyricsDto has
/// nowhere to carry.
///
/// Two kinds of writes, deliberately kept apart (audit2 A-1):
/// repositories *record* what they parsed (`recordParsed`) — that
/// feeds the cascade's per-provider harvest and nothing else. The
/// display slot the overlay reads (`lyrics(forTrackId:)`) is written
/// only by *publishing* (`set`): the single-source fetch publishing
/// its own result, and the cascade publishing what its merge
/// adopted. A parse-time write straight into the display slot used
/// to bypass the cascade's adoption gate entirely: word sync the
/// merge rejected was already on screen (and the view's
/// upgrade-only rule then refused to replace it with the adopted
/// result), while an adopted payload could fail to displace a raw
/// one already showing.
///
/// Not persisted, not thread-safety-hardened beyond a simple lock —
/// this is just a same-process handoff between "lyrics were fetched"
/// and "the overlay wants to render them," both of which happen on
/// the main app process during normal playback.
final class KaraokeLyricsStore {
    static let shared = KaraokeLyricsStore()

    private let lock = NSLock()
    private var cache: [String: KaraokeLyricsDto] = [:]
    private var order: [String] = []
    /// More than the widest prefetch window (20): the playing song must outlast the songs
    /// fetched ahead of it, or its lyrics leave the screen while it plays.
    private let capacity = 24
    /// Counts writes (publishes and parse records alike); `written`
    /// keeps the count of each track's last one.
    private var serial = 0
    private var written: [String: Int] = [:]
    /// Every recent write, attributed to the provider that produced
    /// it (audit B-3). The cascade harvests word sync by reading the
    /// store after its fetch returns; when two karaoke-carrying
    /// sources fetch in parallel, the later one's write used to
    /// overwrite the earlier one's payload before the earlier fetch
    /// read it back, so the earlier source's word sync was lost to
    /// an attribution mismatch. The per-provider record lets each
    /// fetch read back exactly what ITS provider wrote.
    private struct SetRecord {
        var serial: Int
        var providerKey: String
        var lyrics: KaraokeLyricsDto
    }
    private var setRecords: [String: [SetRecord]] = [:]
    private let setRecordCapacity = 16

    private init() {}

    /// The attribution key a payload is filed under: its provider
    /// display name, lowercased. SpicyLyrics leaves `providerName`
    /// nil (it identifies itself via `providerCode`), so its key is
    /// its display name — the same convention the cascade's harvest
    /// attribution check has always used.
    static func providerKey(for lyrics: KaraokeLyricsDto) -> String {
        (lyrics.providerName ?? "SpicyLyrics").lowercased()
    }

    /// Publishes a payload to the display slot: this is what the
    /// karaoke overlay shows. Callers are the delivery paths — the
    /// single-source fetch publishing its own provider's result, the
    /// cascade publishing its merged (gate-adopted) result, and the
    /// offline support publishing a saved entry. A publish also
    /// leaves a set record, so a later harvest in the same window
    /// can still attribute it.
    func set(trackId: String, lyrics: KaraokeLyricsDto) {
        guard !trackId.isEmpty else { return }
        lock.lock()
        cache[trackId] = lyrics
        appendRecord(trackId: trackId, lyrics: lyrics)
        lock.unlock()
        notify()
    }

    /// Records a payload a repository produced while parsing,
    /// WITHOUT publishing it: the display slot is untouched and the
    /// overlay is not notified. The record is there for the harvest
    /// reads (the cascade's per-provider read, the single-source
    /// fetch's publish step) — adoption decides what, if anything,
    /// is later published from it (audit2 A-1). `written` still
    /// advances, so `wasSet`/`settle` keep their meaning of "this
    /// fetch produced karaoke".
    func recordParsed(trackId: String, lyrics: KaraokeLyricsDto) {
        guard !trackId.isEmpty else { return }
        lock.lock()
        appendRecord(trackId: trackId, lyrics: lyrics)
        lock.unlock()
    }

    /// The bookkeeping both write paths share. The lock is held by
    /// the caller.
    private func appendRecord(trackId: String, lyrics: KaraokeLyricsDto) {
        serial += 1
        written[trackId] = serial
        var records = setRecords[trackId] ?? []
        records.append(SetRecord(serial: serial, providerKey: Self.providerKey(for: lyrics), lyrics: lyrics))
        if records.count > setRecordCapacity {
            records.removeFirst(records.count - setRecordCapacity)
        }
        setRecords[trackId] = records
        order.removeAll { $0 == trackId }
        order.append(trackId)
        if order.count > capacity {
            let evicted = order.removeFirst()
            cache[evicted] = nil
            written[evicted] = nil
            setRecords[evicted] = nil
        }
    }

    /// The most recent payload `providerKey`'s provider set for the
    /// track after `mark`, or nil when that provider set nothing in
    /// the window. This is the cascade harvest's read (audit B-3):
    /// unlike `lyrics(forTrackId:)`, another provider's parallel
    /// `set` cannot shadow the payload this fetch's provider wrote.
    func lyrics(forTrackId trackId: String, providerKey: String, since mark: Int) -> KaraokeLyricsDto? {
        lock.lock()
        defer { lock.unlock() }
        return setRecords[trackId]?.last { $0.serial > mark && $0.providerKey == providerKey }?.lyrics
    }

    /// Where a provider fetch starts. The track's lyrics stay in place while it runs, so
    /// Spotify asking again for the same song never hides the button in between.
    func mark() -> Int {
        lock.lock(); defer { lock.unlock() }
        return serial
    }

    /// Whether the track's lyrics were set after `mark`.
    func wasSet(trackId: String, since mark: Int) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return (written[trackId] ?? 0) > mark
    }

    /// Ends a provider fetch: the button shows only lyrics a fetch actually produced, so a
    /// track keeps its entry only if it was set after `mark`.
    func settle(trackId: String, since mark: Int) {
        guard !wasSet(trackId: trackId, since: mark) else { return }
        remove(trackId: trackId)
    }

    /// Drops a track's entry, so a result from an earlier source can never keep the
    /// button alive for a track whose current fetch found nothing.
    func remove(trackId: String) {
        guard !trackId.isEmpty else { return }
        lock.lock()
        let hadEntry = cache.removeValue(forKey: trackId) != nil
        written[trackId] = nil
        setRecords[trackId] = nil
        order.removeAll { $0 == trackId }
        lock.unlock()
        if hadEntry { notify() }
    }

    func lyrics(forTrackId trackId: String) -> KaraokeLyricsDto? {
        lock.lock()
        defer { lock.unlock() }
        return cache[trackId]
    }

    func clear() {
        lock.lock()
        cache = [:]
        order = []
        written = [:]
        setRecords = [:]
        lock.unlock()
        notify()
    }

    func notify() {
        DispatchQueue.main.async { NotificationCenter.default.post(name: .eeveeKaraokeLyricsChanged, object: nil) }
    }
}
