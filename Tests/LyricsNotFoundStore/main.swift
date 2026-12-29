import Foundation
extension UserDefaults { static var container: UserDefaults { .standard } }
func check(_ value: @autoclosure () -> Bool, _ message: String) { if !value() { fatalError(message) } }
let name = "LyricsNotFoundTests-\(UUID())", defaults = UserDefaults(suiteName: name)!
defer { defaults.removePersistentDomain(forName: name) }
let store = LyricsNotFoundStore(defaults: defaults)
check(store.entries(source: 5).isEmpty, "a fresh install started with misses")
store.record("genuine404", source: 5)
check(store.entries(source: 5) == ["genuine404"], "genuine miss not remembered")
let restarted = LyricsNotFoundStore(defaults: defaults)
check(restarted.entries(source: 5) == ["genuine404"], "a miss did not survive a restart")
check(restarted.entries(source: 3).isEmpty, "a miss leaked to another provider")
restarted.succeeded("genuine404", source: 5)
check(restarted.entries(source: 5).isEmpty, "successful retry remained blacklisted")
// Every provider the user can choose starts over after an options change, and for a removed download.
for source in LyricsSource.allCases {
    let id = source.rawValue
    store.record("miss", source: id)
    store.retryLater("later", source: id)
    store.retryLater("removed", source: id)
    store.providerRefused(source: id)
    store.forget(["removed"])
    check(store.waiting(source: id) == ["later"], "\(source) kept the result of a removed download")
    store.resetForLookupOptionsChange()
    check(store.entries(source: id).isEmpty && store.waiting(source: id).isEmpty && store.refusal(source: id) == nil,
          "\(source) kept its results after an options change")
}
print("Lyrics misses: persistence, per-provider scope, cleanup and resets for every provider passed")
