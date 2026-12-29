import Foundation

/// Where a captured ISRC came from — the distinction that decides how far the value may be trusted.
enum CapturedIsrcProvenance: Equatable {
    case authoritative
    case learned
}

/// The captured now-playing metadata (track ID, title, artist, duration, ISRC) as one atomic unit.
final class TrackMetadataCapture {
    struct Snapshot: Equatable {
        var trackId: String
        var title: String?
        var artist: String?
        var durationSeconds: Int? = nil
        var isrc: String?
        var isrcProvenance: CapturedIsrcProvenance?
    }

    private let lock = NSLock()
    private var snapshot: Snapshot?

    /// Replaces the whole capture atomically. An `isrc` supplied here is, by the call contract, the Web API
    /// step's — the one resolution that can supply an ISRC as part of the metadata itself.
    func store(trackId: String, title: String?, artist: String?, durationSeconds: Int? = nil, isrc: String? = nil) {
        lock.lock()
        snapshot = Snapshot(
            trackId: trackId,
            title: title,
            artist: artist,
            durationSeconds: durationSeconds,
            isrc: isrc,
            isrcProvenance: isrc == nil ? nil : .authoritative
        )
        lock.unlock()
    }

    /// The captured snapshot if it belongs to `trackId`.
    func snapshot(for trackId: String) -> Snapshot? {
        lock.lock()
        defer { lock.unlock() }
        guard snapshot?.trackId == trackId else { return nil }
        return snapshot
    }

    /// The captured title/artist if they were captured for `trackId`, with whatever duration and ISRC the
    /// capture holds for it.
    func metadata(for trackId: String) -> (title: String, artist: String, durationSeconds: Int?, isrc: String?)? {
        guard let snapshot = snapshot(for: trackId),
              let title = snapshot.title,
              let artist = snapshot.artist else {
            return nil
        }
        return (title, artist, snapshot.durationSeconds, snapshot.isrc)
    }

    /// The captured ISRC for `trackId`, of either provenance: the offline store's identity keying and the
    /// search queries ask for the recording identity alone.
    func isrc(for trackId: String) -> String? {
        snapshot(for: trackId)?.isrc
    }

    /// The captured ISRC for `trackId` only when it is authoritative (Web API step).
    func authoritativeIsrc(for trackId: String) -> String? {
        guard let snapshot = snapshot(for: trackId),
              snapshot.isrcProvenance == .authoritative else {
            return nil
        }
        return snapshot.isrc
    }

    /// Records an ISRC learned from a provider response for the captured track.
    func learnIsrc(trackId: String, isrc: String) {
        guard !isrc.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }
        guard snapshot?.trackId == trackId,
              snapshot?.isrcProvenance != .authoritative else {
            return
        }
        snapshot?.isrc = isrc
        snapshot?.isrcProvenance = .learned
    }

    /// Drops the capture if it belongs to a different track.
    func clear(unlessTrackId trackId: String) {
        lock.lock()
        if snapshot?.trackId != trackId {
            snapshot = nil
        }
        lock.unlock()
    }
}

/// Title, artists and duration of the track the player last reported, read from the same player state as its
/// ID.
final class PlayerReportedTrack {
    struct Details: Equatable {
        var title: String
        var artist: String
        var durationSeconds: Int?
    }

    static let shared = PlayerReportedTrack()

    private let lock = NSLock()
    private var reported: (trackId: String, details: Details)?

    func record(trackId: String, title: String?, artist: String?, duration: Double?) {
        guard !trackId.isEmpty,
              let title, !title.isEmpty,
              let artist = artist.map(Self.artistWithoutNote), !artist.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }
        // A track still loading has no duration yet; keep the one already known.
        let known = reported?.trackId == trackId ? reported?.details.durationSeconds : nil
        reported = (trackId, Details(
            title: title, artist: artist, durationSeconds: Self.wholeSeconds(duration) ?? known))
    }

    /// The details if the player last reported `trackId`, nil for any other track.
    func details(for trackId: String) -> Details? {
        lock.lock()
        defer { lock.unlock() }
        return reported?.trackId == trackId ? reported?.details : nil
    }

    /// Spotify can add a note after the artists it shows, such as
    /// "GRECAS • Video available"; no provider knows the artist by that name.
    static func artistWithoutNote(_ artist: String) -> String {
        guard let note = artist.range(of: " • ") else { return artist }
        let name = artist[..<note.lowerBound].trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? artist : name
    }

    static func wholeSeconds(_ duration: Double?) -> Int? {
        guard let duration, duration >= 1, duration < 86_400 else { return nil }
        return Int(duration.rounded())
    }
}
