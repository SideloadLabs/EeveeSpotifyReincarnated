import Foundation

func eeveeLog(_ format: String, _ args: CVarArg...) {}

private struct SampleOptions: Codable, Equatable {
    var clearGlass: Bool = false
    var collapseOnScroll: Bool = true
    var layoutOrder: [String] = ["home", "search", "library", "lyrics"]
    var accentTag: String = "default"
}

private let testSuiteName = "EeveeUserDefaultCacheTests-\(UUID().uuidString)"
private let testDefaults = UserDefaults(suiteName: testSuiteName)!
private let testKey = "eeveePerfSampleOptions"

extension UserDefaults {
    @UserDefault(key: testKey, defaultValue: SampleOptions(), container: testDefaults)
    fileprivate static var sampleOptions: SampleOptions
}

private func check(_ condition: @autoclosure () -> Bool, _ message: String) {
    guard condition() else {
        fatalError("FAIL: \(message)")
    }
}

@main
struct UserDefaultCacheRunner {
    static func main() throws {
        defer {
            testDefaults.removePersistentDomain(forName: testSuiteName)
        }

        // 1. Default value before any write.
        let initial = UserDefaults.sampleOptions
        check(initial == SampleOptions(), "Expected default options before any write")
        check(UserDefaults.sampleOptions == initial, "Repeated default reads should stay consistent")

        // 2. Setter write updates both defaults and memory cache immediately.
        let updated = SampleOptions(
            clearGlass: true,
            collapseOnScroll: false,
            layoutOrder: ["search", "home", "library"],
            accentTag: "custom"
        )
        UserDefaults.sampleOptions = updated
        check(UserDefaults.sampleOptions == updated, "Read after setter must reflect updated struct immediately")

        // 3. Direct UserDefaults mutation bypassing wrapper must invalidate cached entry.
        let bypassed = SampleOptions(
            clearGlass: false,
            collapseOnScroll: true,
            layoutOrder: ["library", "home"],
            accentTag: "bypassed"
        )
        let encodedBypassed = try JSONEncoder().encode(bypassed)
        testDefaults.set(encodedBypassed, forKey: testKey)
        check(UserDefaults.sampleOptions == bypassed, "Direct UserDefaults mutation must invalidate stale memory cache")

        // 4. Removal bypassing wrapper must return defaultValue again.
        testDefaults.removeObject(forKey: testKey)
        check(UserDefaults.sampleOptions == SampleOptions(), "Direct removeObject must restore defaultValue")

        // 5. Micro-benchmark: repeated hot reads under cached wrapper vs uncached JSONDecoder.
        UserDefaults.sampleOptions = updated
        let cachedIterations = 20_000
        let t0 = DispatchTime.now().uptimeNanoseconds
        var checksum = 0
        for _ in 0..<cachedIterations {
            let opt = UserDefaults.sampleOptions
            if opt.clearGlass { checksum += opt.layoutOrder.count }
        }
        let cachedElapsedMs = Double(DispatchTime.now().uptimeNanoseconds - t0) / 1_000_000.0
        check(checksum == cachedIterations * updated.layoutOrder.count, "Unexpected benchmark checksum")

        let t1 = DispatchTime.now().uptimeNanoseconds
        let uncachedIterations = 2_000
        var rawChecksum = 0
        for _ in 0..<uncachedIterations {
            if let data = testDefaults.data(forKey: testKey),
               let decoded = try? JSONDecoder().decode(SampleOptions.self, from: data),
               decoded.clearGlass {
                rawChecksum += decoded.layoutOrder.count
            }
        }
        let uncachedElapsedMs = Double(DispatchTime.now().uptimeNanoseconds - t1) / 1_000_000.0
        check(rawChecksum == uncachedIterations * updated.layoutOrder.count, "Unexpected baseline checksum")

        let perCallCacheNs = (cachedElapsedMs * 1_000_000.0) / Double(cachedIterations)
        let perCallDecodeNs = (uncachedElapsedMs * 1_000_000.0) / Double(uncachedIterations)
        check(perCallCacheNs < perCallDecodeNs,
              "Cached reads (\(perCallCacheNs) ns/op) must beat raw JSONDecoder (\(perCallDecodeNs) ns/op)")

        print(String(format: "PASS: UserDefaultCache functional & micro-benchmark passed (cached=%.0f ns/op over %d calls, rawDecode=%.0f ns/op over %d calls)",
                     perCallCacheNs, cachedIterations, perCallDecodeNs, uncachedIterations))
    }
}
