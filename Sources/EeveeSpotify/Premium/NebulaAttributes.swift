import Foundation

// MARK: - Product state on Spotify 9.2: nebula/v1/configuration/attributes
// Up to 9.1 it was enough to rewrite the ObjC product-state surface.

enum NebulaAttributes {
    /// Only 9.2 and later are known to deliver product state this way, so both the request hook and the
    /// response rewrite are limited to them; 9.1.x and older keep their tested behaviour.
    static let isEnabled = UserDefaults.patchType.isPatching
        && EeveeSpotify.hookTarget == .v91
        && !EeveeSpotify.spotifyVersion.hasPrefix("9.1.")

    /// A copy of `request` without the cache validators, so the server cannot
    /// answer 304 and the attributes body reaches our response hooks.
    private static func unconditional(_ request: URLRequest) -> URLRequest {
        var copy = request
        copy.setValue(nil, forHTTPHeaderField: "If-None-Match")
        copy.setValue(nil, forHTTPHeaderField: "If-Modified-Since")
        copy.cachePolicy = .reloadIgnoringLocalCacheData
        writeDebugLog("[Nebula] Stripped cache validators from \(request.url?.path ?? "?")")
        return copy
    }

    // Every data task in the process passes through here, so check the URL on
    // the NSURLRequest and only bridge to URLRequest for the one we rewrite.
    private static func rewriteIfNebula(_ request: AnyObject?) -> AnyObject? {
        guard let nsRequest = request as? NSURLRequest,
              let url = nsRequest.url,
              url.isNebulaAttributes || url.isRemoteConfiguration else { return request }
        return unconditional(nsRequest as URLRequest) as NSURLRequest
    }

    /// Swaps the two NSURLSession task factories Spotify's HTTP client uses.
    static func installRequestHook() {
        guard let cls: AnyClass = NSClassFromString("NSURLSession") else {
            writeDebugLog("[Nebula] Skipped: NSURLSession not found")
            return
        }

        let selector = NSSelectorFromString("dataTaskWithRequest:")
        if let method = class_getInstanceMethod(cls, selector) {
            typealias Fn = @convention(c) (AnyObject, Selector, AnyObject?) -> AnyObject?
            let original = method_getImplementation(method)
            let block: @convention(block) (AnyObject, AnyObject?) -> AnyObject? = { this, request in
                unsafeBitCast(original, to: Fn.self)(this, selector, rewriteIfNebula(request))
            }
            method_setImplementation(method, imp_implementationWithBlock(block))
        }

        let completionSelector = NSSelectorFromString("dataTaskWithRequest:completionHandler:")
        if let method = class_getInstanceMethod(cls, completionSelector) {
            typealias Fn = @convention(c) (AnyObject, Selector, AnyObject?, AnyObject?) -> AnyObject?
            let original = method_getImplementation(method)
            let block: @convention(block) (AnyObject, AnyObject?, AnyObject?) -> AnyObject? = { this, request, handler in
                unsafeBitCast(original, to: Fn.self)(this, completionSelector, rewriteIfNebula(request), handler)
            }
            method_setImplementation(method, imp_implementationWithBlock(block))
        }

        writeDebugLog("[Nebula] Request hook installed")
    }
}

func activateNebulaAttributes() {
    guard NebulaAttributes.isEnabled else { return }
    NebulaAttributes.installRequestHook()
}
