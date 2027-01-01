import Foundation

/// Keeps the custom lyrics view where the user scrolled it, instead of going back to the sung line at once.
final class KaraokeScrollHold {
    static let seconds: TimeInterval = 4

    private var isScrolling = false
    private var heldUntil: TimeInterval = 0
    private var followed: Int?

    /// A finger moves the list, or it still glides after one.
    func scrolling(_ active: Bool, at now: TimeInterval) {
        if active || isScrolling { scrolled(at: now) }
        isScrolling = active
    }

    /// For when only the finger's moves are known, not when they end.
    func scrolled(at now: TimeInterval) {
        heldUntil = now + Self.seconds
    }

    /// The line the list should be at. It keeps its value while held, so a line change missed in that time
    /// shows up as a change when the hold ends.
    func line(following active: Int?, at now: TimeInterval) -> Int? {
        if !isScrolling, now >= heldUntil { followed = active }
        return followed
    }
}
