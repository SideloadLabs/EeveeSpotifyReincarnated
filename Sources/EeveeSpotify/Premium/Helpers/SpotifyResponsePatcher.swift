import Foundation

// Shared by SPTDataLoaderServiceHook and HttpClientURLSessionHook. Lyrics is
// kept in each caller because its async fetch doesn't fit a sync transform.
enum SpotifyResponsePatcher {

    // Patched customize body, replayed for 304s and post-startup re-fetches
    // so ad flags can't re-enable mid-session. Touched from two hook classes on
    // URLSession's concurrent delegate queues — all access is lock-guarded.
    private static let lock = NSLock()
    private static var _cachedCustomizeData: Data?
    private static var _handledCustomizeTasks = Set<ObjectIdentifier>()
    private static var _synthesizedLyricsTasks = Set<ObjectIdentifier>()

    static var cachedCustomizeData: Data? {
        get { lock.lock(); defer { lock.unlock() }; return PixieCustomizeRewrite.apply(_cachedCustomizeData) }
        set {
            lock.lock(); defer { lock.unlock() }
            let newValue = PixieCustomizeRewrite.apply(newValue)
            _cachedCustomizeData = newValue
            // Mirror to disk: on a warm relaunch the customize fetch comes back
            // 304 (no body) and the in-memory cache is empty in the new process.
            // Without the persisted copy there is nothing to replay and
            // Spotify's disk-cached unpatched config re-enables ad flags —
            // the fingerprint behind the "random crashes within minutes of
            // relaunch" reports (empty/unpatched config + ad surfaces that the
            // tweak then kills mid-render).
            UserDefaults.cachedCustomizeData = newValue
        }
    }

    static func markCustomizeTaskHandled(_ task: URLSessionTask) {
        lock.lock(); defer { lock.unlock() }
        _handledCustomizeTasks.insert(ObjectIdentifier(task))
    }

    // Returns true exactly once per task (the task that synthesized the replay).
    static func consumeCustomizeTask(_ task: URLSessionTask) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return _handledCustomizeTasks.remove(ObjectIdentifier(task)) != nil
    }

    static func markSynthesizedLyricsTask(_ task: URLSessionTask) {
        lock.lock(); defer { lock.unlock() }
        _synthesizedLyricsTasks.insert(ObjectIdentifier(task))
    }

    static func consumeSynthesizedLyricsTask(_ task: URLSessionTask) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return _synthesizedLyricsTasks.remove(ObjectIdentifier(task)) != nil
    }

    /// Sign-up requests are only blocked once an account is signed in: without one the
    /// person may still be filling in the sign-up form, which takes longer than 30s.
    static var shouldBlockSignup: Bool { spotifyAccessToken != nil }

    static func shouldBlock(_ url: URL) -> Bool {
        let elapsed = Date().timeIntervalSince(tweakInitTime)
        let path = url.path.lowercased()

        if url.isDeleteToken || url.isSessionInvalidation
            || path.contains("session/purge") || path.contains("token/revoke")
            || url.isAdRelated {
            return true
        }
        if path.contains("/dac/view/v1/") { return true }
        if path.contains("/esperanto/") && (path.contains("ad") || path.contains("slot")) {
            return true
        }

        // 30s grace: signup/public is part of fresh-login; blocking pre-30s
        // breaks first-launch.
        if elapsed > 30 {
            return (shouldBlockSignup && (url.isAccountValidate || url.path.contains("pses/screenconfig")))
                || url.isOndemandSelector
                || url.isTrialsFacade || url.isPremiumMarketing || url.isPendragonFetchMessageList
                || url.isPushkaTokens
                || url.path.contains("apresolve")
                || shouldHandleCustomize(url)
        }
        return false
    }

    // Customize policy shared by shouldBlock/shouldModify. We do NOT blanket-block
    // customize: when the cache is cold there is nothing to replay, and serving an
    // empty body re-enables free-tier flags (crash/ad recurrence). Instead we let
    // the request through to a real 200 (patched on arrival), or synthesize a 200
    // from cache for 304s — see the URLSession hooks.
    static func shouldHandleCustomize(_ url: URL) -> Bool {
        url.isCustomize && UserDefaults.patchType.isPatching
    }

    // F1 (cascade design §4.5): the lyrics condition is split in two.
    // Pass-through is the default for every lyrics response the session
    // hooks see: the official payload is buffered so its colors can be
    // rewritten (and, from F2 on, its components inspected) before delivery.
    static func shouldPassThroughLyrics(_ url: URL) -> Bool {
        url.isLyrics
    }

    // Replacement (the pre-F1 behavior) is now the fallback for when the
    // official response cannot be used; it stays gated on a replacing
    // lyrics source being selected, exactly as before.
    static func shouldReplaceLyrics(_ url: URL) -> Bool {
        BaseLyricsGroup.isActive && url.isLyrics
    }

    static func shouldModify(_ url: URL) -> Bool {
        // Both callers (SPTDataLoaderServiceHook, HttpClientURLSessionHook)
        // belong to SpotifySessionResponsesGroup, so this is only ever
        // reached while that group is active.
        let shouldPatchPremium = PremiumBootstrapGroup.isActive
        let isDAC = url.path.lowercased().contains("/dac/view/v1/")

        return shouldPassThroughLyrics(url)
            || shouldReplaceLyrics(url)
            || (shouldPatchPremium && (
                (url.isNebulaAttributes && NebulaAttributes.isEnabled) ||
                (url.isRemoteConfiguration && NebulaAttributes.isEnabled) ||
                url.isBootstrap || url.isCustomize ||
                url.isPremiumPlanRow || url.isPremiumBadge || url.isPlanOverview ||
                isDAC
            ))
            || BrowsitaSectionStripper.shouldHandle(url)
    }

    static func blockedResponseData(for url: URL) -> Data {
        if url.isAccountValidate {
            return #"{"status":1,"country":"US","is_country_launched":true}"#.data(using: .utf8)!
        }
        if url.isTrialsFacade {
            return #"{"result":"NOT_ELIGIBLE"}"#.data(using: .utf8)!
        }
        if url.isPremiumMarketing {
            return #"{}"#.data(using: .utf8)!
        }
        if url.isSessionInvalidation
            || url.path.contains("session/purge")
            || url.path.contains("token/revoke")
            || url.path.contains("signup/public")
            || url.path.contains("apresolve") {
            // Logout daemons parse the body; synthetic OK keeps them off the
            // actual logout codepath.
            return #"{"status":"OK"}"#.data(using: .utf8)!
        }
        if url.path.contains("pses/screenconfig") {
            return #"{}"#.data(using: .utf8)!
        }
        // A fresh process has nothing in memory yet; the saved copy stands in, as for a 304.
        if shouldHandleCustomize(url), let cached = cachedCustomizeData ?? UserDefaults.cachedCustomizeData {
            return cached
        }
        return Data()
    }

    enum PatchTag: String {
        case bootstrap   = "bootstrap"
        case customize   = "customize"
        case planRow     = "PremiumPlanRow"
        case planBadge   = "YourPremiumBadge"
        case planOverview = "PlanOverview"
        case dacEmpty    = "dac"
        case casitaStrip = "casitaStrip"
        case nebulaAttributes = "nebulaAttributes"
        case remoteConfiguration = "remoteConfiguration"
    }

    struct PatchResult {
        let data: Data
        let tag: PatchTag
    }

    static func patch(url: URL, buffer: Data) throws -> PatchResult? {
        // nebula/v1/configuration/attributes is what feeds product state into the
        // core on 9.2. It normally answers 304 with no body; the request hook in
        // NebulaAttributes drops the cache validators so a real
        // AccountAttributesResponse arrives here and can be rewritten to Premium.
        if url.isNebulaAttributes {
            guard let rewritten = rewriteAccountAttributesData(buffer) else { return nil }
            return PatchResult(data: rewritten, tag: .nebulaAttributes)
        }
        // 9.2's remote configuration, which the bootstrap and customize rewrites no longer reach.
        if url.isRemoteConfiguration {
            guard let rewritten = rewriteRemoteConfigurationData(buffer) else { return nil }
            return PatchResult(data: rewritten, tag: .remoteConfiguration)
        }
        if url.isPremiumPlanRow {
            return PatchResult(
                data: try getPremiumPlanRowData(
                    originalPremiumPlanRow: try PremiumPlanRow(serializedBytes: buffer)
                ),
                tag: .planRow
            )
        }
        if url.isPremiumBadge {
            return PatchResult(data: try getPremiumPlanBadge(), tag: .planBadge)
        }
        if url.isBootstrap {
            var msg = try BootstrapMessage(serializedBytes: buffer)
            UserDefaults.hasPatchedBootstrap = true
            if UserDefaults.patchType == .requests {
                modifyRemoteConfiguration(&msg.ucsResponse)
            }
            return PatchResult(data: try msg.serializedBytes(), tag: .bootstrap)
        }
        if url.isCustomize {
            var msg = try CustomizeMessage(serializedBytes: buffer)
            modifyRemoteConfiguration(&msg.response)
            let data = try msg.serializedData()
            cachedCustomizeData = data
            return PatchResult(data: data, tag: .customize)
        }
        if url.isPlanOverview {
            return PatchResult(data: try getPlanOverviewData(), tag: .planOverview)
        }
        if url.path.lowercased().contains("/dac/view/v1/") {
            // Empty body = "no ad to render" to the DAC consumer.
            return PatchResult(data: Data(), tag: .dacEmpty)
        }
        if BrowsitaSectionStripper.shouldHandle(url) {
            let stripped = BrowsitaSectionStripper.strip(buffer, url: url)
            // Songs with saved provider lyrics get Spotify's own lyrics card under the player.
            if let withCard = NativeLyricsCard.insert(into: stripped ?? buffer, url: url) {
                return PatchResult(data: withCard, tag: .casitaStrip)
            }
            if let stripped {
                return PatchResult(data: stripped, tag: .casitaStrip)
            }
            // Ad survived in a feed we parse but found no marker in — visible
            // only via this log. Testers hitting ads can now hand us the exact
            // feed + payload size to dig new markers out of.
            writeDebugLog("[STRIP] no-match \(url.path) size=\(buffer.count)")
            return nil
        }
        return nil
    }
}
