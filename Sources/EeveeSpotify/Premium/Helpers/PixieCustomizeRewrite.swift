import Foundation

/// Applies the Pixie companion's offline entitlements to a customize body. Eevee replays its own saved copy
/// of the customize response on every warm relaunch (the server answers 304) and for re-fetches.
enum PixieCustomizeRewrite {
    private typealias Rewrite = @convention(c) (NSData, Bool) -> NSData

    private static let rewrite: Rewrite? = {
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "SAPRewriteOfflineConfig") else {
            return nil
        }
        return unsafeBitCast(symbol, to: Rewrite.self)
    }()

    static func apply(_ data: Data?) -> Data? {
        guard let data, !data.isEmpty, let rewrite else { return data }
        return rewrite(data as NSData, false) as Data
    }
}
