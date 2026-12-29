import Foundation

/// Where a captured ISRC came from — the distinction that decides
/// how far the value may be trusted.
///
/// Only an ISRC from the Web API step is *authoritative*: that
/// resolution is keyed by the track ID itself, so the ISRC is
/// certainly the track's own recording. An ISRC *learned* from a
/// provider response is a claim by that provider about the query it
/// answered; it is good enough to aim an ISRC lookup (the providers
/// now verify what comes back against the queried track), but it
/// must never act as a recording identity on its own — in
/// particular it must not key or unlock saved cascade entries,
/// where a wrong value would serve one recording's confirmed result
/// for another.
enum CapturedIsrcProvenance: Equatable {
    case authoritative
    case learned
}

/// The captured now-playing metadata (track ID, title, artist,
/// duration, ISRC) as one atomic unit.
///
/// The values are only ever replaced together, under a lock:
/// a store that carries no ISRC clears the slot, so a value learned
/// for one track can never ride into the next track's capture. That
/// carry-over was the wrong-track bug: the resolution steps for a
/// new track wrote its id/title/artist over the old capture but left
/// the old ISRC in place, the next resolution adopted it as the new
/// track's own, and an ISRC-first provider (lrc.red) served the
/// previous track's lyrics under the new track's ID.
///
/// Kept free of UIKit/Orion so the state transitions are host
/// testable (Tests/TrackMetadataCapture); the hook-side globals in
/// V91TrackMetadataCapture delegate here.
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

    /// Replaces the whole capture atomically. An `isrc` supplied
    /// here is, by the call contract, the Web API step's — the one
    /// resolution that can supply an ISRC as part of the metadata
    /// itself — so it is recorded as authoritative. A store without
    /// an ISRC clears the slot (and its provenance) unconditionally:
    /// the new track's ISRC is unknown until its own resolution or a
    /// provider response for *it* supplies one.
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

    /// The captured title/artist if they were captured for
    /// `trackId`, with whatever duration and ISRC the capture holds
    /// for it.
    func metadata(for trackId: String) -> (title: String, artist: String, durationSeconds: Int?, isrc: String?)? {
        guard let snapshot = snapshot(for: trackId),
              let title = snapshot.title,
              let artist = snapshot.artist else {
            return nil
        }
        return (title, artist, snapshot.durationSeconds, snapshot.isrc)
    }

    /// The captured ISRC for `trackId`, of either provenance: the
    /// offline store's identity keying and the search queries ask
    /// for the recording identity alone, and a capture that
    /// positively belongs to this track ID is the only one that may
    /// answer. Callers that would *serve or file* another track's
    /// saved result by this value must use
    /// `authoritativeIsrc(for:)` instead.
    func isrc(for trackId: String) -> String? {
        snapshot(for: trackId)?.isrc
    }

    /// The captured ISRC for `trackId` only when it is
    /// authoritative (Web API step). A learned ISRC never answers
    /// here, so an ISRC-keyed saved entry is served or filed only
    /// under an identity that is certainly this track's own — the
    /// download path's rule (its ISRC comes from its own ID-keyed
    /// metadata resolution) applied to the capture as well.
    func authoritativeIsrc(for trackId: String) -> String? {
        guard let snapshot = snapshot(for: trackId),
              snapshot.isrcProvenance == .authoritative else {
            return nil
        }
        return snapshot.isrc
    }

    /// Records an ISRC learned from a provider response for the
    /// captured track. Only the ISRC slot is filled, and only when
    /// the capture belongs to `trackId`: the title/artist pair is
    /// untouched, so a provider's say-so can never re-attribute the
    /// capture to a different song. A learned value never displaces
    /// an authoritative one — if the Web API step already named
    /// this recording, a provider's differing claim is about some
    /// other recording and is dropped.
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

/// Title, artists and duration of the track the player last reported,
/// read from the same player state as its ID. The now-playing
/// information is updated separately, so it can still describe the
/// previous song when the player already reports the next one.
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
