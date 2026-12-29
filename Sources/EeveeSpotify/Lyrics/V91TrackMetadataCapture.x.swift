import Orion
import UIKit
import MediaPlayer

// The captured track metadata for 9.1.6 lives in one atomic unit
// (TrackMetadataCapture, Models): the id/title/artist/ISRC are only
// ever replaced together, under its lock — the capture is written
// and read from several threads at once (Spotify's request threads,
// the prefetch queue, and the real fetch path during rapid
// skipping), and a half-updated capture is exactly how a previous
// track's ISRC once rode into the next track's resolutions. All
// access goes through the helpers below; nothing reads or writes
// the state directly.
let trackMetadataCapture = TrackMetadataCapture()

private final class TrackDetailsResultBox {
    private let lock = NSLock()
    private var value: (title: String, artist: String, isrc: String?, durationSeconds: Int?)?

    func set(_ result: (title: String, artist: String, isrc: String?, durationSeconds: Int?)?) {
        lock.lock()
        value = result
        lock.unlock()
    }

    func get() -> (title: String, artist: String, isrc: String?, durationSeconds: Int?)? {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}

/// Stores a captured metadata triple atomically. The ISRC is stored
/// alongside (only the Web API step can supply one); it belongs to the
/// same positively ID-matched resolution as the title/artist pair, so
/// it inherits their trust — see the adoption rules in CustomLyrics.
/// A store without an ISRC clears the slot: the new track's ISRC is
/// unknown until its own resolution supplies one.
func storeCapturedTrackMetadata(trackId: String, title: String?, artist: String?, durationSeconds: Int? = nil, isrc: String? = nil) {
    trackMetadataCapture.store(trackId: trackId, title: title, artist: artist, durationSeconds: durationSeconds, isrc: isrc)
}

/// Returns the captured title/artist if they were captured for `trackId`.
func capturedTrackMetadata(for trackId: String) -> (title: String, artist: String, durationSeconds: Int?, isrc: String?)? {
    trackMetadataCapture.metadata(for: trackId)
}

/// The captured ISRC for `trackId`, without requiring the
/// title/artist pair: the search queries ask for the recording
/// identity alone, and a capture that positively belongs to this
/// track ID is the only one that may answer — the same
/// positive-ID-match rule as the metadata itself. The value is
/// whatever the capture holds: the Web API step's ISRC (the one
/// resolution whose ISRC is certainly this track's own), or one
/// learned from a provider response for this track. Callers that
/// would serve or file a saved entry by this value must use
/// `capturedTrackAuthoritativeIsrc(for:)` instead.
func capturedTrackIsrc(for trackId: String) -> String? {
    trackMetadataCapture.isrc(for: trackId)
}

/// The captured ISRC for `trackId` only when it is authoritative —
/// supplied by the Web API step, the one resolution whose ISRC is
/// certainly this track's own. A learned ISRC (a provider's claim
/// about the query it answered) never unlocks an ISRC-keyed saved
/// entry: serving or filing one recording's confirmed cascade
/// result under another's identity is the saved-entry form of the
/// wrong-track bug.
func capturedTrackAuthoritativeIsrc(for trackId: String) -> String? {
    trackMetadataCapture.authoritativeIsrc(for: trackId)
}

/// Records an ISRC learned for a track whose metadata is already
/// captured — from a provider response for that very track (LiriQo's
/// track/metadata `isrc`, PetitLyrics' search hit, SpicyLyrics'
/// `ids.isrc`). Only the ISRC slot is filled, and only when the
/// capture belongs to `trackId`: the title/artist pair is untouched,
/// so a provider's say-so can never re-attribute the capture to a
/// different song. The learned value is marked as such (see
/// CapturedIsrcProvenance): it may aim the next resolution's ISRC
/// lookups, but it never displaces an authoritative ISRC and never
/// acts as a recording identity for saved entries.
func learnCapturedTrackIsrc(trackId: String, isrc: String) {
    trackMetadataCapture.learnIsrc(trackId: trackId, isrc: isrc)
}

/// Drops the captured metadata if it belongs to a different track.
func clearCapturedTrackMetadata(unlessTrackId trackId: String) {
    trackMetadataCapture.clear(unlessTrackId: trackId)
}

// Function to fetch track details using Spotify API if we have a token.
// The response also carries the track's ISRC (`external_ids.isrc`),
// which used to be parsed away; it is returned as well because the
// offline cache's identity keying needs it, and this ID-keyed request
// is the one resolution whose ISRC is certainly this track's own.
// The track's duration (`duration_ms`) is returned for the same
// reason and from the same trust: provider signature matching
// (LRCLIB) and record verification key on it.
func fetchTrackDetails(trackId: String, token: String) -> (title: String, artist: String, isrc: String?, durationSeconds: Int?)? {
    guard let encodedId = trackId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
          let url = URL(string: "https://api.spotify.com/v1/tracks/\(encodedId)") else { return nil }

    var request = URLRequest(url: url)
    request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
    request.timeoutInterval = 3.0

    let resultBox = TrackDetailsResultBox()
    let semaphore = DispatchSemaphore(value: 0)

    let task = URLSession.shared.dataTask(with: request) { data, response, error in
        defer { semaphore.signal() }

        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status != 200 {
            writeDebugLog("[Lyrics] \(trackId): Web API gave no track details (HTTP \(status))")
        }

        guard let data = data, error == nil else { return }

        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let name = json["name"] as? String,
           let artists = json["artists"] as? [[String: Any]],
           let firstArtist = artists.first,
           let artistName = firstArtist["name"] as? String {
            let isrc = (json["external_ids"] as? [String: Any])?["isrc"] as? String
            let durationSeconds = (json["duration_ms"] as? NSNumber).map { Int(round($0.doubleValue / 1000)) }
            resultBox.set((name, artistName, (isrc?.isEmpty == false) ? isrc : nil, durationSeconds))
        }
    }

    task.resume()
    guard semaphore.wait(timeout: .now() + 3.0) == .success else {
        task.cancel()
        return nil
    }

    return resultBox.get()
}
