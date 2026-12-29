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

let reported = PlayerReportedTrack()
reported.record(trackId: "one", title: "Golden Epoca", artist: "GRECAS • Vídeo disponible", duration: 150.762)
expect(reported.details(for: "one") == .init(title: "Golden Epoca", artist: "GRECAS", durationSeconds: 151), "the note after the artist is dropped")
reported.record(trackId: "one", title: "Golden Epoca", artist: "GRECAS", duration: 0)
expect(reported.details(for: "one")?.durationSeconds == 151, "a later report without a duration keeps the known one")
reported.record(trackId: "two", title: "De Tal Plaza Tal Castilla", artist: "Tatox, Mixino", duration: 0)
expect(reported.details(for: "two") == .init(title: "De Tal Plaza Tal Castilla", artist: "Tatox, Mixino", durationSeconds: nil), "every artist is kept, the previous track's duration is not")
expect(reported.details(for: "one") == nil, "only the track last reported is answered")
reported.record(trackId: "three", title: "", artist: "Artist", duration: 90)
expect(reported.details(for: "three") == nil, "a report without a title is not used")
expect(PlayerReportedTrack.artistWithoutNote(" • ") == " • ", "a name is never emptied")
expect(PlayerReportedTrack.wholeSeconds(.nan) == nil, "an invalid duration is refused")

print(failures == 0 ? "TrackMetadataCapture: all checks passed" : "\(failures) check(s) failed")
exit(failures == 0 ? 0 : 1)
