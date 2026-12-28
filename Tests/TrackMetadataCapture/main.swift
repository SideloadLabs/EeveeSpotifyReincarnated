import Foundation

// Host-side checks for the captured now-playing metadata.
//
//   swiftc Sources/EeveeSpotify/Lyrics/Models/TrackMetadataCapture.swift \
//     Tests/TrackMetadataCapture/main.swift \
//     -o /tmp/track-metadata-capture-tests && /tmp/track-metadata-capture-tests

var failures = 0
func expect(_ condition: Bool, _ label: String) {
    if !condition { failures += 1; print("FAIL: \(label)") }
}

let capture = TrackMetadataCapture()
capture.store(trackId: "one", title: "Song", artist: "Artist", durationSeconds: 215)
expect(capture.metadata(for: "one")?.durationSeconds == 215, "the duration is kept for the next lookup of the same track")
capture.learnIsrc(trackId: "one", isrc: "AA1234567890")
expect(capture.metadata(for: "one")?.durationSeconds == 215, "learning an ISRC keeps the duration")
expect(capture.metadata(for: "two") == nil, "another track gets nothing")
capture.store(trackId: "two", title: "Other", artist: "Artist")
expect(capture.metadata(for: "two")?.title == "Other", "the next track replaces the capture")
expect(capture.metadata(for: "two")?.durationSeconds == nil, "the previous track's duration is not carried over")
expect(capture.metadata(for: "two")?.isrc == nil, "the previous track's ISRC is not carried over")

print(failures == 0 ? "TrackMetadataCapture: all checks passed" : "\(failures) check(s) failed")
exit(failures == 0 ? 0 : 1)
