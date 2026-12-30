import Foundation

/// Spotify asks for a song's lyrics again right after an error, up to 14 times in 5 seconds. This keeps those
/// repeats from reaching a provider that has already said twice that it does not have the song.
final class LyricsRetryLimit {
    static let shared = LyricsRetryLimit()
    private static let attempts = 2
    private static let window: TimeInterval = 60
    private let pause: TimeInterval
    private let lock = NSLock()
    private var misses: [String: (count: Int, last: TimeInterval)] = [:]

    init(pause: TimeInterval = 0.3) { self.pause = pause }

    /// `key`: the provider, the options and all that is known of the song, so a new title or server asks again.
    func fetch<T>(_ key: String, now: TimeInterval = ProcessInfo.processInfo.systemUptime, _ ask: () throws -> T) throws -> T {
        lock.lock()
        misses = misses.filter { now - $0.value.last < Self.window }
        let count = misses[key]?.count ?? 0
        lock.unlock()
        guard count < Self.attempts else {
            // About what asking takes, so that Spotify does not repeat its request any faster.
            Thread.sleep(forTimeInterval: pause)
            throw LyricsError.noSuchSong
        }
        do {
            let result = try ask()
            lock.lock(); misses[key] = nil; lock.unlock()
            return result
        } catch LyricsError.noSuchSong {
            lock.lock(); misses[key] = ((misses[key]?.count ?? 0) + 1, now); lock.unlock()
            throw LyricsError.noSuchSong
        }
    }
}
