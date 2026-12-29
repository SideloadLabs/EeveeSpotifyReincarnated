import Foundation

// Test double: LyricsError's messages go through String.localized, whose real implementation lives in
// String+Extension.swift (UIKit-dependent, not part of this suite).
extension String {
    var localized: String { self }
}

func check(_ value: @autoclosure () -> Bool, _ message: String) {
    if !value() { fatalError(message) }
}

var asked = 0
func miss(_ limit: LyricsRetryLimit, _ key: String = "song", now: TimeInterval = 100) -> LyricsError? {
    do {
        try limit.fetch(key, now: now) { asked += 1; throw LyricsError.noSuchSong }
        return nil
    } catch { return error as? LyricsError }
}

// Spotify repeats a failed request many times: the provider gets two, Spotify always the same error.
var limit = LyricsRetryLimit(pause: 0)
for _ in 0..<14 { check(miss(limit) == .noSuchSong, "a repeat must fail like the first request") }
check(asked == 2, "the provider must be asked twice, not \(asked) times")

// Another song or provider is not held back, and the same song is asked again a minute later.
_ = miss(limit, "other")
check(asked == 3, "another song must be asked")
_ = miss(limit, now: 159)
check(asked == 3, "still the same minute")
_ = miss(limit, now: 161)
check(asked == 4, "a minute later the song must be asked again")

// A song found at the second try is not a miss any more.
limit = LyricsRetryLimit(pause: 0)
_ = miss(limit)
check((try? limit.fetch("song", now: 100) { "lyrics" }) == "lyrics", "the second try must reach the provider")
asked = 0
_ = miss(limit); _ = miss(limit)
check(asked == 2, "finding the song must clear its misses")

// Only "no such song" counts: a network error is asked again every time.
limit = LyricsRetryLimit(pause: 0)
asked = 0
for _ in 0..<5 {
    do { try limit.fetch("song", now: 100) { asked += 1; throw URLError(.timedOut) } }
    catch { check((error as? URLError)?.code == .timedOut, "the error must arrive unchanged") }
}
check(asked == 5, "a network error must not be remembered")

// A held repeat takes a moment, so Spotify does not ask faster than before.
limit = LyricsRetryLimit(pause: 0.2)
_ = miss(limit); _ = miss(limit)
let start = Date()
_ = miss(limit)
check(Date().timeIntervalSince(start) >= 0.19, "a held repeat must wait")

print("LyricsRetryLimit: OK")
