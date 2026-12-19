import Foundation

private final class UserDefaultCache {
    struct Entry {
        let rawData: NSData?
        let value: Any
    }

    static let shared = UserDefaultCache()

    private let lock = NSLock()
    private var entries: [ObjectIdentifier: [String: Entry]] = [:]
    private var versions: [ObjectIdentifier: [String: UInt64]] = [:]

    func get<T: Decodable>(container: UserDefaults, key: String, defaultValue: @autoclosure () -> T) -> T {
        let cid = ObjectIdentifier(container)

        lock.lock()
        let startVersion = versions[cid]?[key] ?? 0
        let cached = entries[cid]?[key]
        lock.unlock()

        let rawObj = container.object(forKey: key)
        let currentNSData = rawObj as? NSData

        if let cached, let typed = cached.value as? T {
            if currentNSData == nil && cached.rawData == nil {
                return typed
            }
            if let cur = currentNSData, let prev = cached.rawData,
               (cur === prev || cur.isEqual(to: prev as Data)) {
                return typed
            }
        }

        let resolved: T
        if let cur = currentNSData {
            let decoded = try? JSONDecoder().decode(T.self, from: cur as Data)
            if decoded == nil {
                // A silent fallback here once turned Liquid Glass
                // off for whole launches (2026-12-14): the stored
                // JSON was missing a field added later, the decode
                // failed, and the default (glass disabled) won with
                // nothing in the log to show for it.
                eeveeLog("[EeveeSpotify][Settings] Decode failed for %@: falling back to defaults (%lu bytes stored)",
                         key, cur.length)
            }
            resolved = decoded ?? defaultValue()
        } else {
            resolved = defaultValue()
        }

        lock.lock()
        let currentVersion = versions[cid]?[key] ?? 0
        if currentVersion == startVersion {
            var containerMap = entries[cid] ?? [:]
            containerMap[key] = Entry(rawData: currentNSData, value: resolved)
            entries[cid] = containerMap
        }
        lock.unlock()

        return resolved
    }

    func set<T: Encodable>(container: UserDefaults, key: String, value: T) {
        guard let encoded = try? JSONEncoder().encode(value) else { return }
        let nsData = encoded as NSData
        let cid = ObjectIdentifier(container)

        lock.lock()
        container.set(nsData, forKey: key)
        var verMap = versions[cid] ?? [:]
        verMap[key] = (verMap[key] ?? 0) &+ 1
        versions[cid] = verMap
        var containerMap = entries[cid] ?? [:]
        containerMap[key] = Entry(rawData: nsData, value: value)
        entries[cid] = containerMap
        lock.unlock()
    }
}

@propertyWrapper
struct UserDefault<T: Codable> {
    let key: String
    let defaultValue: T
    var container: UserDefaults = .standard

    var wrappedValue: T {
        get {
            UserDefaultCache.shared.get(container: container, key: key, defaultValue: defaultValue)
        }
        set {
            UserDefaultCache.shared.set(container: container, key: key, value: newValue)
        }
    }
}
