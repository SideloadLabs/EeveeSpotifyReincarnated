import Orion
import UIKit
import MediaPlayer

// The captured track metadata for 9.1.6 lives in one atomic unit (TrackMetadataCapture, Models): the
// id/title/artist/ISRC are only ever replaced together, under its lock.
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

/// Stores a captured metadata triple atomically. The ISRC is stored alongside (only the Web API step can
/// supply one); it belongs to the same positively ID-matched resolution as the title/artist pair.
func storeCapturedTrackMetadata(trackId: String, title: String?, artist: String?, durationSeconds: Int? = nil, isrc: String? = nil) {
    trackMetadataCapture.store(trackId: trackId, title: title, artist: artist, durationSeconds: durationSeconds, isrc: isrc)
}

/// Returns the captured title/artist if they were captured for `trackId`.
func capturedTrackMetadata(for trackId: String) -> (title: String, artist: String, durationSeconds: Int?, isrc: String?)? {
    trackMetadataCapture.metadata(for: trackId)
}

/// The captured ISRC for `trackId`, without requiring the title/artist pair: the search queries ask for the
/// recording identity alone.
func capturedTrackIsrc(for trackId: String) -> String? {
    trackMetadataCapture.isrc(for: trackId)
}

/// The captured ISRC for `trackId` only when it is authoritative — supplied by the Web API step, the one
/// resolution whose ISRC is certainly this track's own.
func capturedTrackAuthoritativeIsrc(for trackId: String) -> String? {
    trackMetadataCapture.authoritativeIsrc(for: trackId)
}

/// Records an ISRC learned for a track whose metadata is already captured — from a provider response for that
/// very track (LiriQo's track/metadata `isrc`, PetitLyrics' search hit, SpicyLyrics' `ids.isrc`).
func learnCapturedTrackIsrc(trackId: String, isrc: String) {
    trackMetadataCapture.learnIsrc(trackId: trackId, isrc: isrc)
}

/// Drops the captured metadata if it belongs to a different track.
func clearCapturedTrackMetadata(unlessTrackId trackId: String) {
    trackMetadataCapture.clear(unlessTrackId: trackId)
}

// Function to fetch track details using Spotify API if we have a token.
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
