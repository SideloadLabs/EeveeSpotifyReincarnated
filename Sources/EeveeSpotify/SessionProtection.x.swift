import Orion
import Foundation

// MARK: - Session Logout Protection
// Blocks the logout paths Spotify triggers when it decides the account isn't premium:
// logout selectors, Ably revocation messages, session-invalidation endpoints, and
// OAuth expiry. Each group is runtime-gated so renamed selectors don't crash on 9.1.x.

struct SessionLogoutAuthHookGroup: HookGroup { }
struct SessionLogoutConnectivityHookGroup: HookGroup { }
struct SessionLogoutAblyHookGroup: HookGroup { }
struct SessionLogoutNetworkHookGroup: HookGroup { }

// Ably action name mapping for readable logs
private let ablyActionNames: [Int: String] = [
    0: "heartbeat", 1: "ack", 2: "nack", 3: "connect", 4: "connected",
    5: "disconnect", 6: "disconnected", 7: "close", 8: "closed", 9: "error",
    10: "attach", 11: "attached", 12: "detach", 13: "detached",
    14: "presence", 15: "message", 16: "sync", 17: "auth"
]

// MARK: - SPTAuthSessionImplementation — Core Session Hooks

private let sessionAllowLogoutLock = NSLock()
private var sessionAllowLogoutValue = false
private let expiryTimerQueue = DispatchQueue(label: "com.eevee.session.expiry", qos: .utility)
private var expiryTimerKey: UInt8 = 0

private func setObjectIvarIfObjectType(_ obj: AnyObject, ivarName: String, value: AnyObject) {
    guard let ivar = class_getInstanceVariable(type(of: obj), ivarName),
          let encoding = ivar_getTypeEncoding(ivar),
          encoding.pointee == UInt8(ascii: "@") else {
        return
    }
    object_setIvar(obj, ivar, value)
}

class SPTAuthSessionHook: ClassHook<NSObject> {
    typealias Group = SessionLogoutAuthHookGroup
    static let targetName = "SPTAuthSessionImplementation"

    // orion:new
    static var allowLogout: Bool {
        get { sessionAllowLogoutLock.lock(); defer { sessionAllowLogoutLock.unlock() }; return sessionAllowLogoutValue }
        set { sessionAllowLogoutLock.lock(); defer { sessionAllowLogoutLock.unlock() }; sessionAllowLogoutValue = newValue }
    }

    func logout() {
        let elapsed = Int(Date().timeIntervalSince(tweakInitTime))
        if SPTAuthSessionHook.allowLogout {
            writeDebugLog("[AUTH] Allowed logout() at \(elapsed)s")
            orig.logout()
        } else {
            writeDebugLog("[AUTH] Blocked logout() at \(elapsed)s")
        }
    }

    func logoutWithReason(_ reason: AnyObject?) {
        let elapsed = Int(Date().timeIntervalSince(tweakInitTime))
        if SPTAuthSessionHook.allowLogout {
            writeDebugLog("[AUTH] Allowed logoutWithReason at \(elapsed)s")
            orig.logoutWithReason(reason)
        } else {
            writeDebugLog("[AUTH] Blocked logoutWithReason at \(elapsed)s")
        }
    }

    func callSessionDidLogoutOnDelegateWithReason(_ reason: AnyObject?) {
        let elapsed = Int(Date().timeIntervalSince(tweakInitTime))
        if SPTAuthSessionHook.allowLogout {
            orig.callSessionDidLogoutOnDelegateWithReason(reason)
        } else {
            writeDebugLog("[AUTH] Blocked callSessionDidLogoutOnDelegate at \(elapsed)s")
        }
    }

    func logWillLogoutEventWithLogoutReason(_ reason: AnyObject?) {
        let elapsed = Int(Date().timeIntervalSince(tweakInitTime))
        if SPTAuthSessionHook.allowLogout {
            orig.logWillLogoutEventWithLogoutReason(reason)
        } else {
            writeDebugLog("[AUTH] Blocked logWillLogoutEvent at \(elapsed)s")
        }
    }

    func destroy() {
        let elapsed = Int(Date().timeIntervalSince(tweakInitTime))
        if SPTAuthSessionHook.allowLogout {
            orig.destroy()
        } else {
            let trace = Thread.callStackSymbols.prefix(15).joined(separator: "\n")
            writeDebugLog("[AUTH] Blocked session destroy at \(elapsed)s\n[TRACE] \(trace)")
        }
    }

    func productStateUpdated(_ state: AnyObject?) {
        let elapsed = Int(Date().timeIntervalSince(tweakInitTime))
        let clsName = state.map { NSStringFromClass(type(of: $0)) } ?? "nil"
        writeDebugLog("[AUTH] productStateUpdated at \(elapsed)s (\(clsName))")
        orig.productStateUpdated(state)
    }

    func tryReconnect(_ arg1: AnyObject?, toAP arg2: AnyObject?) {
        let elapsed = Int(Date().timeIntervalSince(tweakInitTime))
        writeDebugLog("[AUTH] tryReconnect at \(elapsed)s")
        orig.tryReconnect(arg1, toAP: arg2)
    }
}

// MARK: - SessionServiceImpl (Connectivity_SessionImpl module)

class SessionServiceImplHook: ClassHook<NSObject> {
    typealias Group = SessionLogoutConnectivityHookGroup
    static let targetName = "_TtC24Connectivity_SessionImpl18SessionServiceImpl"

    func automatedLogoutThenLogin() {
        let elapsed = Int(Date().timeIntervalSince(tweakInitTime))
        writeDebugLog("[SESSION] Blocked automatedLogoutThenLogin at \(elapsed)s")
    }

    func userInitiatedLogout() {
        let elapsed = Int(Date().timeIntervalSince(tweakInitTime))
        if Thread.isMainThread {
            writeDebugLog("[SESSION] Allowed userInitiatedLogout at \(elapsed)s (main thread)")
            SPTAuthSessionHook.allowLogout = true
            orig.userInitiatedLogout()
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) {
                SPTAuthSessionHook.allowLogout = false
            }
        } else {
            writeDebugLog("[SESSION] Blocked automated userInitiatedLogout at \(elapsed)s (bg thread)")
        }
    }

    func sessionDidLogout(_ session: AnyObject?, withReason reason: AnyObject?) {
        let elapsed = Int(Date().timeIntervalSince(tweakInitTime))
        if SPTAuthSessionHook.allowLogout {
            orig.sessionDidLogout(session, withReason: reason)
        } else {
            writeDebugLog("[SESSION] Blocked sessionDidLogout at \(elapsed)s")
        }
    }
}

// MARK: - SPTAuthLegacyLoginControllerImplementation

class LegacyLoginControllerHook: ClassHook<NSObject> {
    typealias Group = SessionLogoutAuthHookGroup
    static let targetName = "SPTAuthLegacyLoginControllerImplementation"

    func sessionDidLogout(_ session: AnyObject?, withReason reason: AnyObject?) {
        let elapsed = Int(Date().timeIntervalSince(tweakInitTime))
        if SPTAuthSessionHook.allowLogout {
            orig.sessionDidLogout(session, withReason: reason)
        } else {
            writeDebugLog("[LEGACY] Blocked sessionDidLogout at \(elapsed)s")
        }
    }

    func destroySession() {
        let elapsed = Int(Date().timeIntervalSince(tweakInitTime))
        if SPTAuthSessionHook.allowLogout {
            orig.destroySession()
        } else {
            writeDebugLog("[LEGACY] Blocked destroySession at \(elapsed)s")
        }
    }

    func forgetStoredCredentials() {
        let elapsed = Int(Date().timeIntervalSince(tweakInitTime))
        if SPTAuthSessionHook.allowLogout {
            orig.forgetStoredCredentials()
        } else {
            writeDebugLog("[LEGACY] Blocked forgetStoredCredentials at \(elapsed)s")
        }
    }

    func invalidate() {
        let elapsed = Int(Date().timeIntervalSince(tweakInitTime))
        if SPTAuthSessionHook.allowLogout {
            orig.invalidate()
        } else {
            writeDebugLog("[LEGACY] Blocked invalidate at \(elapsed)s")
        }
    }
}

// Returns the first name the runtime knows, for classes Spotify moves between
// modules. Falls back to the first name so a miss still logs a real class name.
func classNameFallback(_ names: String...) -> String {
    names.first { NSClassFromString($0) != nil } ?? names[0]
}

// MARK: - OauthAccessTokenBridge — Extend token expiry
// Private class holding the OAuth expiry. Forcing a far-future expiresAt keeps
// the internal timer from marking the token expired. Spotify 9.2 moved it from
// Connectivity_SessionImpl to Authentication_AuthAPI.

class OauthAccessTokenBridgeHook: ClassHook<NSObject> {
    typealias Group = SessionLogoutConnectivityHookGroup
    static let targetName = classNameFallback(
        "_TtC22Authentication_AuthAPIP33_51216C0E0622094D354255A3124BC44D22OauthAccessTokenBridge",
        "_TtC24Connectivity_SessionImplP33_831B98CC28223E431E21CD27ADD20AF222OauthAccessTokenBridge"
    )

    func expiresAt() -> Any {
        let farFuture = Date(timeIntervalSinceNow: 365 * 24 * 60 * 60)
        return farFuture
    }

    func setExpiresAt(_ date: Any) {
        let farFuture = Date(timeIntervalSinceNow: 365 * 24 * 60 * 60)
        orig.setExpiresAt(farFuture)
    }

    // set the ivar directly: C++ writes it without going through the ObjC setter
    func `init`() -> NSObject? {
        guard let result = orig.`init`() else { return nil }
        extendExpiryIvar(on: result)
        startExpiryExtender(on: result)
        return result
    }

    // orion:new
    // Backing ivar is _expiresAt (readonly property, so C++ writes it directly).
    func extendExpiryIvar(on obj: NSObject) {
        let farFuture = Date(timeIntervalSinceNow: 365 * 24 * 60 * 60) as NSDate
        setObjectIvarIfObjectType(obj, ivarName: "_expiresAt", value: farFuture)
    }

    private static var extenderStartedKey: UInt8 = 0

    // orion:new
    func startExpiryExtender(on obj: NSObject) {
        // `init` can run again for the same bridge; without a once-guard each
        // call would attach another repeating timer for the same instance.
        if objc_getAssociatedObject(obj, &Self.extenderStartedKey) != nil { return }
        objc_setAssociatedObject(
            obj, &Self.extenderStartedKey, NSNumber(value: true),
            .OBJC_ASSOCIATION_RETAIN_NONATOMIC
        )

        let timer = DispatchSource.makeTimerSource(queue: expiryTimerQueue)
        timer.schedule(deadline: .now() + 60, repeating: 60, leeway: .seconds(5))
        timer.setEventHandler { [weak timer, weak obj] in
            guard let strongObj = obj else {
                timer?.cancel()
                return
            }
            let farFuture = Date(timeIntervalSinceNow: 365 * 24 * 60 * 60) as NSDate
            setObjectIvarIfObjectType(strongObj, ivarName: "_expiresAt", value: farFuture)
        }
        objc_setAssociatedObject(obj, &expiryTimerKey, timer, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        timer.resume()
    }
}



// NOTE: ColdStartupTimeKeeperImplementation is a pure Swift class (not NSObject).
// Cannot hook it with Orion — crashes with targetHasIncompatibleType.
// NOTE: executeBlockRunner on SPTAsyncNativeTimerManagerThreadImpl is too broad —
// blocking it kills ALL timers including playback advancement.

// MARK: - Ably WebSocket Transport Hooks
// Intercepts Ably real-time messages to block server-side logout/revocation events

// Blocked Ably protocol actions:
// 5=disconnect, 6=disconnected, 7=close, 8=closed, 9=error, 12=detach, 13=detached, 17=auth
private let blockedAblyActions: Set<Int> = [5, 6, 7, 8, 9, 12, 13, 17]

private func extractAblyAction(_ text: String) -> Int? {
    guard let range = text.range(of: "\"action\":") else { return nil }
    let afterAction = text[range.upperBound...]
    let digits = afterAction.prefix(while: { $0.isNumber })
    return Int(digits)
}

class ARTWebSocketTransportHook: ClassHook<NSObject> {
    typealias Group = SessionLogoutAblyHookGroup
    static let targetName = "ARTWebSocketTransport"

    func webSocket(_ ws: AnyObject?, didReceiveMessage message: AnyObject?) {
        if let msgString = message as? String {
            if let action = extractAblyAction(msgString) {
                let actionName = ablyActionNames[action] ?? "unknown"
                let elapsed = Int(Date().timeIntervalSince(tweakInitTime))
                if blockedAblyActions.contains(action) {
                    writeDebugLog("[ABLY] Blocked action \(action) (\(actionName)) at \(elapsed)s")
                    return
                }
                // action-15 'ap://product-state-update' messages trigger a customize
                // re-fetch that can re-enable ad flags; drop them.
                if action == 15 {
                    writeDebugLog("[ABLY] Message (action 15, len=\(msgString.count)) at \(elapsed)s")
                    if msgString.contains("product-state-update") ||
                       msgString.contains("product_state_update") ||
                       msgString.contains("productStateUpdate") {
                        writeDebugLog("[ABLY] Blocked product-state-update message at \(elapsed)s")
                        return
                    }
                }
            }
        }
        orig.webSocket(ws, didReceiveMessage: message)
    }

    func webSocket(_ ws: AnyObject?, didFailWithError error: AnyObject?) {
        let elapsed = Int(Date().timeIntervalSince(tweakInitTime))
        writeDebugLog("[ABLY] Blocked WebSocket didFailWithError at \(elapsed)s")
    }
}

// MARK: - Ably SRWebSocket Frame Hook

class ARTSRWebSocketHook: ClassHook<NSObject> {
    typealias Group = SessionLogoutAblyHookGroup
    static let targetName = "ARTSRWebSocket"

    func _handleFrameWithData(_ data: NSData?, opCode code: Int) {
        if code == 1,
           let rawData = data as Data?,
           let text = String(data: rawData, encoding: .utf8) {
            if let action = extractAblyAction(text) {
                let actionName = ablyActionNames[action] ?? "unknown"
                let elapsed = Int(Date().timeIntervalSince(tweakInitTime))
                if blockedAblyActions.contains(action) {
                    writeDebugLog("[ABLY-SR] Blocked frame action \(action) (\(actionName)) at \(elapsed)s")
                    return
                }
                // same as ARTWebSocketTransportHook: drop product-state-update messages
                if action == 15 {
                    writeDebugLog("[ABLY-SR] Message (action 15, len=\(text.count)) at \(elapsed)s")
                    if text.contains("product-state-update") ||
                       text.contains("product_state_update") ||
                       text.contains("productStateUpdate") {
                        writeDebugLog("[ABLY-SR] Blocked product-state-update message at \(elapsed)s")
                        return
                    }
                }
            }
        }
        orig._handleFrameWithData(data, opCode: code)
    }
}

// MARK: - Global URLSessionTask hook to catch auth traffic bypassing SPTDataLoaderService

class URLSessionTaskResumeHook: ClassHook<NSObject> {
    typealias Group = SessionLogoutNetworkHookGroup
    static let targetName = "NSURLSessionTask"

    func resume() {
        if let task = target as? URLSessionTask,
           let url = task.currentRequest?.url ?? task.originalRequest?.url,
           let host = url.host?.lowercased() {

            let elapsed = Date().timeIntervalSince(tweakInitTime)
            let elapsedInt = Int(elapsed)
            let path = url.path

            // `host` is already lowercased here, so feed it (and the
            // lowercased path) straight to the matcher core instead of
            // paying for the same lowercasing again inside isAdRelated.
            // The core receives exactly the values the property would
            // have computed, so the verdict is unchanged.
            if url.isAdRelated(host: host, path: path.lowercased()) {
                writeDebugLog("[ORACLE][NET_BLOCK] Cancelled ad task at \(elapsedInt)s: \(host)\(path)")
                task.cancel()
                return
            }

            // These four predicates each feed two consumers below: the
            // auth-related decision and the post-startup block checks.
            // They are pure substring checks over the immutable `host`
            // / `path` locals, so evaluating each once, here, cannot
            // change any outcome — it only skips the duplicate scans.
            // The consumers keep their original order: ad check above,
            // then the auth log, then the block checks.
            let isApresolve = host.contains("apresolve")
            let hasDeleteToken = path.contains("DeleteToken")
            let hasSignup = path.contains("signup/public")
            let hasScreenConfig = path.contains("pses/screenconfig")

            // bootstraps pass through: modifyRemoteConfiguration is idempotent, and
            // cancelling the second one broke fresh login on 9.1.34.
            let isAuthRelated = host.contains("login5") ||
                isApresolve ||
                (host.contains("googleapis.com") && path.contains("/token")) ||
                path.contains("bootstrap/v1/bootstrap") ||
                hasDeleteToken ||
                hasSignup ||
                hasScreenConfig ||
                path.contains("logout") ||
                path.contains("sign-out") ||
                path.contains("session/purge") ||
                path.contains("token/revoke") ||
                path.contains("auth/expire") ||
                path.contains("product-state") ||
                path.contains("melody") ||
                path.contains("auth/v1")

            if isAuthRelated {
                let method = task.currentRequest?.httpMethod ?? "?"
                writeDebugLog("[NET] Auth request: \(method) \(host)\(path) at \(elapsedInt)s")
            }

            // NOTE: Do NOT block login5 or googleapis.com/token.
            // login5 re-auths every ~3 min; blocking it causes a crash/panic loop.
            // Logout protection comes from blocking session destroy, DeleteToken, etc. below.

            // Block outgoing DeleteToken/signup requests at network level
            // Only block after initial startup (30s) to allow fresh login/signup
            if host.contains("spotify") || host.contains("spclient") {
                if elapsed > 30 && hasDeleteToken {
                    writeDebugLog("[NET] Cancelled DeleteToken at \(elapsedInt)s")
                    task.cancel()
                    return
                }
                if elapsed > 30 && hasSignup && SpotifyResponsePatcher.shouldBlockSignup {
                    writeDebugLog("[NET] Cancelled signup/public at \(elapsedInt)s")
                    task.cancel()
                    return
                }
                if elapsed > 30 && hasScreenConfig && SpotifyResponsePatcher.shouldBlockSignup {
                    writeDebugLog("[NET] Cancelled pses/screenconfig at \(elapsedInt)s")
                    task.cancel()
                    return
                }
                // customize re-fetches (AuthFetcher, every few hours) can use a
                // background URLSession that bypasses the DataLoaderService hook and
                // re-enable ads; cancel them past the 30s startup window.
                if elapsed > 30 && path.contains("v1/customize") {
                    writeDebugLog("[NET] Cancelled customize re-fetch at \(elapsedInt)s")
                    task.cancel()
                    return
                }
                if elapsed > 30 && isApresolve {
                    writeDebugLog("[NET] Cancelled apresolve at \(elapsedInt)s")
                    task.cancel()
                    return
                }
            }
        }
        orig.resume()
    }
}


