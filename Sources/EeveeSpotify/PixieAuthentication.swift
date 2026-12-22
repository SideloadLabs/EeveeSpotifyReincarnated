import Foundation

// Reuse the headers of Spotify's own spclient requests, as observed on the
// wire in the device logs: authorization, client-token, the app identity and
// the client-id/locale/time headers the native app sends with them.
// Values stay in memory; the manager never logs or persists credentials.
@objc(PixieAuthentication)
final class PixieAuthentication: NSObject {
    private static let lock = NSLock()
    private static var captured: [String: String] = [:]
    private static var capturedAt = Date.distantPast

    static func capture(_ request: URLRequest?, session: URLSession?) {
        guard let host = request?.url?.host?.lowercased(),
              host.hasSuffix(".spotify.com"), host.contains("spclient") else { return }
        let names: Set<String> = [
            "authorization", "client-token", "spotify-app-version", "app-platform", "user-agent",
            "x-client-id", "accept-language", "time-zone"
        ]
        var values: [String: String] = [:]
        for (key, value) in session?.configuration.httpAdditionalHeaders ?? [:] {
            guard let name = key as? String, let text = value as? String,
                  names.contains(name.lowercased()) else { continue }
            values[name.lowercased()] = text
        }
        for (name, value) in request?.allHTTPHeaderFields ?? [:] where names.contains(name.lowercased()) {
            values[name.lowercased()] = value
        }
        guard values["authorization"]?.hasPrefix("Bearer ") == true else { return }
        lock.lock()
        captured = values
        capturedAt = Date()
        lock.unlock()
    }

    @objc(headersWithCompletion:)
    static func headers(completion: @escaping (NSDictionary) -> Void) {
        lock.lock()
        let values = Date().timeIntervalSince(capturedAt) < 300 ? captured : [:]
        lock.unlock()
        completion(values as NSDictionary)
    }
}
