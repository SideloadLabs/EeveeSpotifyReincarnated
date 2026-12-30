import Foundation

private func expect(_ condition: Bool, _ message: String) {
    guard condition else { fatalError("FAIL: \(message)") }
}

private func seek(_ start: Int, offset: Int = 0, song: Int? = 200) -> Int? {
    KaraokeLineTouch.seekMs(lineStartMs: start, timingOffsetMs: offset, songSeconds: song)
}

// The view shows line N when the position, minus the user's correction, reaches its start. The position makes the
// trip to the player in seconds and comes back cut to whole milliseconds, as KaraokePlaybackTracker does.
for offset in [-10_000, -300, 0, 300, 10_000] {
    for start in stride(from: 0, to: 180_000, by: 7) {
        guard let target = seek(start, offset: offset) else { fatalError("FAIL: \(start) is inside the song") }
        let reported = Int(max(0, Double(target) / 1000) * 1000)
        expect(reported - offset >= start, "line at \(start) with offset \(offset) is not reached by \(reported)")
        expect(target >= 0 && target <= max(0, start + offset) + 50, "the start of the line is not cut")
    }
}

expect(seek(199_000) != nil, "a line before the end")
expect(seek(200_000) == nil, "a line at the end would skip to the next song")
expect(seek(199_480) != nil && seek(199_495) == nil, "the song may end half a second before its rounded length")
expect(seek(250_000, song: nil) != nil, "song length not known yet")

var hold = KaraokeScrollHold()
expect(hold.line(following: nil, at: 99) == nil, "the intro has no line")
expect(hold.line(following: 1, at: 100) == 1, "nothing touched yet")
hold.scrolling(false, at: 100)
expect(hold.line(following: 2, at: 100.1) == 2, "the view's own scrolling ends without a hold")
hold.scrolling(true, at: 100)
expect(hold.line(following: 3, at: 200) == 2, "held as long as the finger moves the list")
hold.scrolling(false, at: 200)
expect(hold.line(following: 3, at: 203.9) == 2, "held for a while after the last move")
expect(hold.line(following: 3, at: 204) == 3, "a line change missed meanwhile is made up for when the hold ends")
hold.scrolling(true, at: 300)
hold.scrolling(false, at: 300)
hold.scrolling(false, at: 303)
expect(hold.line(following: 4, at: 304) == 4, "idle reports do not extend it")
hold.scrolled(at: 500)
expect(hold.line(following: 5, at: 503) == 4 && hold.line(following: 5, at: 504) == 5, "older iOS: held after each move")

// Tapped after scrolling by hand, with line 10 sung meanwhile.
hold = KaraokeScrollHold()
expect(hold.line(following: 9, at: 100) == 9, "following")
hold.scrolling(true, at: 101)
hold.tapped(30, at: 102)
expect(hold.line(following: 10, at: 102.1) == 30, "the old place is not followed before the player gets there")
expect(hold.line(following: 30, at: 102.3) == 30, "the player is at the tapped line")
expect(hold.line(following: 31, at: 102.4) == 31, "a tapped line is followed at once")
hold.tapped(5, at: 200)
expect(hold.line(following: 32, at: 201.9) == 5 && hold.line(following: 32, at: 202) == 32, "the player never got there")
hold.tapped(5, at: 300)
hold.scrolling(true, at: 300.1)
hold.scrolling(false, at: 300.2)
expect(hold.line(following: 5, at: 300.3) == 5 && hold.line(following: 6, at: 304) == 5, "scrolled again after the tap")
expect(hold.line(following: 6, at: 304.2) == 6, "and followed again")
print("Karaoke line touch tests passed")
