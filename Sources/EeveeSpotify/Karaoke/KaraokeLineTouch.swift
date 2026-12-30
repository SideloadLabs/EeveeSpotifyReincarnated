import Foundation

/// Where a touched line of the custom lyrics view sends the song.
enum KaraokeLineTouch {
    /// A paused player reports the exact place it was sent to, and rounding could leave it just before the line.
    static let marginMs = 10

    /// The song position that makes the line the sung one, or nil when the song ends before it (lyrics of a
    /// longer version): seeking there would skip to the next song.
    static func seekMs(lineStartMs: Int, timingOffsetMs: Int, songSeconds: Int?) -> Int? {
        let target = max(0, lineStartMs + timingOffsetMs) + marginMs
        // The length is rounded to whole seconds: the song may end half a second earlier.
        if let songSeconds, target >= songSeconds * 1000 - 500 { return nil }
        return target
    }
}

/// Keeps the custom lyrics view where the user scrolled it, instead of going back to the sung line at once.
final class KaraokeScrollHold {
    static let seconds: TimeInterval = 4
    /// The longest wait for the player to report that it is at a tapped line.
    static let seekSeconds: TimeInterval = 2

    private var isScrolling = false
    private var heldUntil: TimeInterval = 0
    private var awaitsTappedLine = false
    private var followed: Int?

    /// A finger moves the list, or it still glides after one.
    func scrolling(_ active: Bool, at now: TimeInterval) {
        if active || isScrolling { scrolled(at: now) }
        isScrolling = active
    }

    /// For when only the finger's moves are known, not when they end.
    func scrolled(at now: TimeInterval) {
        heldUntil = now + Self.seconds
        awaitsTappedLine = false
    }

    /// The song goes to this line. Until the player reports it, the sung line is still the old one.
    func tapped(_ line: Int, at now: TimeInterval) {
        isScrolling = false
        heldUntil = now + Self.seekSeconds
        awaitsTappedLine = true
        followed = line
    }

    /// The line the list should be at. It keeps its value while held, so a line change missed in that time
    /// shows up as a change when the hold ends.
    func line(following active: Int?, at now: TimeInterval) -> Int? {
        if awaitsTappedLine, active == followed {
            awaitsTappedLine = false
            heldUntil = 0
        }
        if !isScrolling, now >= heldUntil { followed = active }
        return followed
    }
}
