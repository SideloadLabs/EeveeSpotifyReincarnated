import Foundation
import os

private final class UserDefaultCache {
    struct Entry {
        let rawData: NSData?
        let value: Any
    }

    static let shared = UserDefaultCache()

    private var lock = os_unfair_lock_s()
    private var entries: [ObjectIdentifier: [String: Entry]] = [:]
    private let decoder = JSONDecoder()
    private let encoder = JSONEncoder()

    func get<T: Decodable>(container: UserDefaults, key: String, defaultValue: @autoclosure () -> T) -> T {
        let cid = ObjectIdentifier(container)
        let rawObj = container.object(forKey: key)
        let currentNSData = rawObj as? NSData

        os_unfair_lock_lock(&lock)
        let cached = entries[cid]?[key]
        os_unfair_lock_unlock(&lock)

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
            os_unfair_lock_lock(&lock)
            let decoded = try? decoder.decode(T.self, from: cur as Data)
            os_unfair_lock_unlock(&lock)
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

        os_unfair_lock_lock(&lock)
        var containerMap = entries[cid] ?? [:]
        containerMap[key] = Entry(rawData: currentNSData, value: resolved)
        entries[cid] = containerMap
        os_unfair_lock_unlock(&lock)

        return resolved
    }

    func set<T: Encodable>(container: UserDefaults, key: String, value: T) {
        os_unfair_lock_lock(&lock)
        let encoded = try? encoder.encode(value)
        os_unfair_lock_unlock(&lock)

        guard let encoded else { return }
        let nsData = encoded as NSData
        container.set(nsData, forKey: key)

        let cid = ObjectIdentifier(container)
        os_unfair_lock_lock(&lock)
        var containerMap = entries[cid] ?? [:]
        containerMap[key] = Entry(rawData: nsData, value: value)
        entries[cid] = containerMap
        os_unfair_lock_unlock(&lock)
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
