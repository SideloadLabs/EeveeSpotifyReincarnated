import Foundation

private func expect(_ condition: Bool, _ message: String) {
    guard condition else { fatalError("FAIL: \(message)") }
}

let hold = KaraokeScrollHold()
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
print("KaraokeScrollHold tests passed")
