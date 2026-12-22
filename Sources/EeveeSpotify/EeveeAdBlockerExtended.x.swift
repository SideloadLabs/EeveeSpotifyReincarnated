// TESTING: extended ad blocker for Swift Service-based ad surfaces
// (Evo home brand-ads, NPV under-player ad, in-stream audio, native ads).
// Hooks SPTService -load on each ad service and skips orig so the service
// stays inert. Per-surface bool flips below if one needs disabling.

import Orion
import Foundation
import UIKit
import ObjectiveC.runtime

// Every service has its own group. Spotify rolls these modules out
// independently, so one missing/renamed class must not disable the rest of the
// blocker on sideloaded/rootless builds either.
struct AdsServiceImplGroup: HookGroup {}
struct InStreamAdsServiceGroup: HookGroup {}
struct EmbeddedNPVServiceGroup: HookGroup {}
struct LeavebehindAdsBaseServiceGroup: HookGroup {}
struct LeavebehindAdsBaseInternalServiceGroup: HookGroup {}
struct SponsoredContextServiceGroup: HookGroup {}
struct SponsoredContextNPBAttachmentServiceGroup: HookGroup {}
struct SponsoredPlaylistHeaderServiceGroup: HookGroup {}
struct SponsoredPlaylistHeaderViewGroup: HookGroup {}
struct NativeAdsLoggerServiceGroup: HookGroup {}
struct SponsoredCtxAttachmentGroup: HookGroup {}
struct ScrollFeedAdViewGroup: HookGroup {}
struct ScrollFeedAdServiceGroup: HookGroup {}
struct ScrollFeedAdControllerGroup: HookGroup {}
struct RealTimeAdControllerServiceGroup: HookGroup {}
struct AdsBaseSwiftServiceGroup: HookGroup {}
struct AdsBaseServiceGroup: HookGroup {}
struct AudioAdPiPCoordinatorServiceGroup: HookGroup {}
struct AdsInstrumentationServiceGroup: HookGroup {}
struct AdsElementServiceGroup: HookGroup {}
struct RewardedAdFetchControllerServiceGroup: HookGroup {}
struct AdOnAppOpenServiceGroup: HookGroup {}
struct EmbeddedCTACardsServiceGroup: HookGroup {}
struct EmbeddedPlaylistServiceGroup: HookGroup {}
struct NativeAdsElementServiceGroup: HookGroup {}
struct OnDemandAdEventLoggerServiceGroup: HookGroup {}
struct CoreURLSessionAdsGroup: HookGroup {}
struct AdOnAppOpenScreenGroup: HookGroup {}
struct InterruptingVideoAdScreenGroup: HookGroup {}

private let killAdsServiceImpl         = true
private let killInStreamAdsService     = true
private let killEmbeddedNPVService     = true
private let killNativeAdsLoggerService = true
private let killSponsoredCtxAttachment = true
private let logAdBlockerEvents         = true

@inline(__always)
private func adlog(_ what: String) {
    if logAdBlockerEvents {
        writeDebugLog("[AdBlock] suppressed \(what)")
    }
}

// Activation diagnostics also go to the debug file — NSLog alone never
// reached the tester log and hid whether hooks actually attached.
private func ablog(_ message: String) {
    writeDebugLog("[AdBlock] \(message)")
}

// Swift classes register in the ObjC runtime lazily, so NSClassFromString at
// tweak-init time can miss classes that exist (build-3 tester log: every
// scroll-feed service kill skipped as "unavailable" while the ad rendered).
// Brute-force the registered class list as a fallback, cached after the first
// scan so every activation lookup shares one pass.
private let classListCacheLock = NSLock()
private var classListByNameCache: [String: AnyClass] = [:]
private var classListByNameCacheBuilt = false

func findTweakClass(_ name: String) -> AnyClass? {
    if let cls = NSClassFromString(name) { return cls }
    classListCacheLock.lock()
    if classListByNameCacheBuilt {
        let hit = classListByNameCache[name]
        classListCacheLock.unlock()
        return hit
    }
    classListCacheLock.unlock()

    // objc_copyClassList returns AutoreleasingUnsafeMutablePointer; subscripting
    // triggers retain/autorelease msgSend which aborts on iOS 26+ (same trap as
    // EeveeProbes). objc_getClassList with a raw buffer sidesteps it.
    let total = objc_getClassList(nil, 0)
    guard total > 0 else { return nil }
    let buf = UnsafeMutablePointer<AnyClass>.allocate(capacity: Int(total))
    defer { buf.deallocate() }
    let n = objc_getClassList(AutoreleasingUnsafeMutablePointer<AnyClass>(buf), total)
    let count = min(Int(n), Int(total))
    var built: [String: AnyClass] = [:]
    built.reserveCapacity(count)
    for i in 0..<count {
        let raw = UnsafeRawPointer(buf).load(fromByteOffset: i * MemoryLayout<UnsafeRawPointer>.size,
                                              as: UnsafeRawPointer.self)
        let cls = unsafeBitCast(raw, to: AnyClass.self)
        built[String(cString: class_getName(cls))] = cls
    }
    classListCacheLock.lock()
    classListByNameCache = built
    classListByNameCacheBuilt = true
    let hit = classListByNameCache[name]
    classListCacheLock.unlock()
    return hit
}

class AdsServiceImplKill: ClassHook<NSObject> {
    typealias Group = AdsServiceImplGroup
    static let targetName: String = "_TtC19AdsPlatform_AdsImpl14AdsServiceImpl"
    func load() {
        if killAdsServiceImpl { adlog("AdsServiceImpl.load"); return }
        orig.load()
    }
}

class InStreamAdsServiceKill: ClassHook<NSObject> {
    typealias Group = InStreamAdsServiceGroup
    static let targetName: String = "_TtC29AdsNowPlaying_InStreamAdsImpl18InStreamAdsService"
    func load() {
        if killInStreamAdsService { adlog("InStreamAdsService.load"); return }
        orig.load()
    }
}

class EmbeddedNPVServiceImplKill: ClassHook<NSObject> {
    typealias Group = EmbeddedNPVServiceGroup
    static let targetName: String = "_TtC29AdsNowPlaying_EmbeddedNPVImpl22EmbeddedNPVServiceImpl"
    func load() {
        if killEmbeddedNPVService { adlog("EmbeddedNPVServiceImpl.load"); return }
        orig.load()
    }
}

// Spotify 9.1.66+ can render the under-player card through a separate
// "unified leavebehind" pipeline. It does not depend on EmbeddedNPVServiceImpl.
class LeavebehindAdsBaseServiceKill: ClassHook<NSObject> {
    typealias Group = LeavebehindAdsBaseServiceGroup
    static let targetName: String =
        "_TtC36AdsStandalone_LeavebehindAdsBaseImpl25LeavebehindAdsBaseService"

    func load() {
        adlog("LeavebehindAdsBaseService.load")
        return
    }
}

class LeavebehindAdsBaseInternalServiceKill: ClassHook<NSObject> {
    typealias Group = LeavebehindAdsBaseInternalServiceGroup
    static let targetName: String =
        "_TtC36AdsStandalone_LeavebehindAdsBaseImpl33LeavebehindAdsBaseInternalService"

    func load() {
        adlog("LeavebehindAdsBaseInternalService.load")
        return
    }
}

// Native sponsored surfaces are separate from AdsServiceImpl in 9.1.x.
// Blocking their SPTService entry points keeps sponsored headers and the
// Now Playing Bar attachment from being constructed at all.
class SponsoredContextServiceKill: ClassHook<NSObject> {
    typealias Group = SponsoredContextServiceGroup
    static let targetName =
        "_TtC35AdsEmbedded_AdsSponsoredContextImpl30AdsSponsoredContextServiceImpl"

    func load() {
        adlog("AdsSponsoredContextServiceImpl.load")
        return
    }
}

class SponsoredContextNPBAttachmentServiceKill: ClassHook<NSObject> {
    typealias Group = SponsoredContextNPBAttachmentServiceGroup
    static let targetName =
        "_TtC48AdsEmbedded_AdsSponsoredContextNPBAttachmentImpl43AdsSponsoredContextNPBAttachmentServiceImpl"

    func load() {
        adlog("AdsSponsoredContextNPBAttachmentServiceImpl.load")
        return
    }
}

class SponsoredPlaylistHeaderServiceKill: ClassHook<NSObject> {
    typealias Group = SponsoredPlaylistHeaderServiceGroup
    static let targetName =
        "_TtC42AdsEmbedded_AdsSponsoredPlaylistHeaderImpl37AdsSponsoredPlaylistHeaderServiceImpl"

    func load() {
        adlog("AdsSponsoredPlaylistHeaderServiceImpl.load")
        return
    }
}

private func hideAdCardHost(of view: UIView) {
    var ancestor = view.superview
    var hops = 0
    while let current = ancestor, hops < 8 {
        if current is UICollectionViewCell || current is UITableViewCell {
            current.isHidden = true
            current.isUserInteractionEnabled = false
            current.backgroundColor = .clear
            return
        }
        ancestor = current.superview
        hops += 1
    }
}

// Rendering fallback for a sponsored header that was already materialized
// before its service hook became active. Generic Spotify banners stay intact.
// Hide in place, never detach: hosts can activate constraints against these
// views after attach, and a detached view turns that into a
// "no common ancestor" NSLayoutConstraint exception (the CMP banner crash,
// confirmed on device 2026-11-26). The same applies to every view kill in
// this file.
class SponsoredPlaylistHeaderViewKill: ClassHook<UIView> {
    typealias Group = SponsoredPlaylistHeaderViewGroup
    static let targetName =
        "_TtC18AdsPlatform_ECMKit37AdsSponsoredPlaylistHeaderCentralView"

    func didMoveToSuperview() {
        orig.didMoveToSuperview()
        target.isHidden = true
        target.isUserInteractionEnabled = false
        if target.superview != nil {
            adlog("AdsSponsoredPlaylistHeaderCentralView")
        }
    }
}

// Full-screen ad pages (found in the 9.2.x binary). Their controllers are plain UIViewControllers, so they can
// be hooked even though the services behind them are Swift-only: the page is hidden the moment it appears
// and dismissed without animation. Never detached, same reasoning as the view kills above.
private func dismissAdScreen(_ controller: UIViewController, _ name: String) {
    controller.view.isHidden = true
    controller.view.isUserInteractionEnabled = false
    if controller.presentingViewController != nil || controller.isBeingPresented {
        controller.dismiss(animated: false)
    }
    adlog(name)
}

class AdOnAppOpenScreenKill: ClassHook<UIViewController> {
    typealias Group = AdOnAppOpenScreenGroup
    static let targetName = "_TtC29AdsStandalone_AdOnAppOpenImpl25AdOnAppOpenViewController"

    func viewWillAppear(_ animated: Bool) {
        orig.viewWillAppear(animated)
        target.view.isHidden = true
    }

    func viewDidAppear(_ animated: Bool) {
        orig.viewDidAppear(animated)
        dismissAdScreen(target, "AdOnAppOpenViewController")
    }
}

class InterruptingVideoAdScreenKill: ClassHook<UIViewController> {
    typealias Group = InterruptingVideoAdScreenGroup
    static let targetName =
        "_TtC41AdsStandalone_InterruptingVideoAdPageImpl42InterruptingVideoAdContainerViewController"

    func viewWillAppear(_ animated: Bool) {
        orig.viewWillAppear(animated)
        target.view.isHidden = true
    }

    func viewDidAppear(_ animated: Bool) {
        orig.viewDidAppear(animated)
        dismissAdScreen(target, "InterruptingVideoAdContainerViewController")
    }
}

class NativeAdsLoggerServiceImplKill: ClassHook<NSObject> {
    typealias Group = NativeAdsLoggerServiceGroup
    static let targetName: String = "_TtC20NativeAds_LoggerImpl26NativeAdsLoggerServiceImpl"
    func load() {
        if killNativeAdsLoggerService { adlog("NativeAdsLoggerServiceImpl.load"); return }
        orig.load()
    }
}

// Passive log only — returning nil from init would crash the alloc chain.
// Upstream events are starved by killing AdsServiceImpl above.
class SponsoredCtxAttachmentProbe: ClassHook<NSObject> {
    typealias Group = SponsoredCtxAttachmentGroup
    static let targetName: String =
        "_TtC48AdsEmbedded_AdsSponsoredContextNPBAttachmentImpl25AdModelChangedEventSource"
    func `init`() -> Target {
        if killSponsoredCtxAttachment {
            adlog("SponsoredCtxAttachment.init (passive)")
        }
        return orig.`init`()
    }
}

// Now Playing scroll-feed ad card ("Montblanc Legend Elixir · Adverti…" in the
// scrollsita/NPV feed). The feed payload (spotify.scrollsita.v1.EmbeddedAd /
// ImageBrandAd) is rendered by EmbeddedAdAdapterElementUI, and
// EmbeddedCTAElementsServiceImpl provisions the embedded-CTA/ad adapter tree.
// Same hide-on-attach pattern as SponsoredPlaylistHeaderViewKill above.
class EmbeddedAdAdapterElementUIKill: ClassHook<NSObject> {
    typealias Group = ScrollFeedAdViewGroup
    static let targetName =
        "_TtC35AdsEmbedded_EmbeddedCTAElementsImpl26EmbeddedAdAdapterElementUI"

    func didMoveToSuperview() {
        orig.didMoveToSuperview()
        guard let view = target as? UIView else { return }
        view.isHidden = true
        view.isUserInteractionEnabled = false
        hideAdCardHost(of: view)
        if view.superview != nil {
            adlog("EmbeddedAdAdapterElementUI (scroll-feed ad card)")
        }
    }
}

class EmbeddedCTAElementsServiceImplKill: ClassHook<NSObject> {
    typealias Group = ScrollFeedAdServiceGroup
    static let targetName =
        "_TtC35AdsEmbedded_EmbeddedCTAElementsImpl30EmbeddedCTAElementsServiceImpl"

    func load() {
        adlog("EmbeddedCTAElementsServiceImpl.load")
    }
}

// Second scroll-feed pipeline: EmbeddedAdControllerServiceImpl wires the
// scrollsita EmbeddedAd/ImageBrandAd payloads into renderable ad elements.
// Starving it covers the case where the CTA service path is bypassed.
class EmbeddedAdControllerServiceImplKill: ClassHook<NSObject> {
    typealias Group = ScrollFeedAdControllerGroup
    static let targetName =
        "_TtC36AdsEmbedded_EmbeddedAdControllerImpl31EmbeddedAdControllerServiceImpl"

    func load() {
        adlog("EmbeddedAdControllerServiceImpl.load")
    }
}

// Broader embedded-ad pipeline kills (every name verified in the 9.1.84
// binary). The scroll card rendered despite the EmbeddedAdAdapterElementUI
// view kill, so the pipeline is starved one layer deeper and sibling render
// paths are covered too.
class EmbeddedAdAdapterElementProviderKill: ClassHook<NSObject> {
    typealias Group = ScrollFeedAdControllerGroup
    static let targetName =
        "_TtC35AdsEmbedded_EmbeddedCTAElementsImpl32EmbeddedAdAdapterElementProvider"

    func load() {
        adlog("EmbeddedAdAdapterElementProvider.load")
    }
}

// Playlist-feed ad controllers (EmbeddedAd sections injected into playlist
// scroll contexts; sibling pipeline of the NPV scroll feed).
class PlaylistAdControllerV2Kill: ClassHook<NSObject> {
    typealias Group = ScrollFeedAdControllerGroup
    static let targetName =
        "_TtC32AdsEmbedded_EmbeddedPlaylistImpl22PlaylistAdControllerV2"

    func load() {
        adlog("PlaylistAdControllerV2.load")
    }
}

class PlaylistAdControllerImplKill: ClassHook<NSObject> {
    typealias Group = ScrollFeedAdControllerGroup
    static let targetName =
        "_TtC32AdsEmbedded_EmbeddedPlaylistImpl24PlaylistAdControllerImpl"

    func load() {
        adlog("PlaylistAdControllerImpl.load")
    }
}

// Leavebehind ad elements under the player (EmbeddedAdPresentationKit).
class LeavebehindAdElementProviderKill: ClassHook<NSObject> {
    typealias Group = ScrollFeedAdControllerGroup
    static let targetName =
        "_TtC37AdsEmbedded_EmbeddedAdPresentationKit28LeavebehindAdElementProvider"

    func load() {
        adlog("LeavebehindAdElementProvider.load")
    }
}

// Spotify 9.1.88 real-time ad controller and sibling Swift ad services.
class RealTimeAdControllerServiceKill: ClassHook<NSObject> {
    typealias Group = RealTimeAdControllerServiceGroup
    static let targetName =
        "_TtC36AdsPlatform_RealTimeAdControllerImpl31RealTimeAdControllerServiceImpl"

    func load() {
        adlog("RealTimeAdControllerServiceImpl.load")
    }
}

class AdsBaseSwiftServiceKill: ClassHook<NSObject> {
    typealias Group = AdsBaseSwiftServiceGroup
    static let targetName =
        "_TtC28AdsPlatform_AdsBaseSwiftImpl23AdsBaseSwiftServiceImpl"

    func load() {
        adlog("AdsBaseSwiftServiceImpl.load")
    }
}

// Spotify 9.2 replaced AdsPlatform_AdsBaseSwiftImpl with AdsPlatform_AdsBaseImpl.
class AdsBaseServiceKill: ClassHook<NSObject> {
    typealias Group = AdsBaseServiceGroup
    static let targetName =
        "_TtC23AdsPlatform_AdsBaseImpl18AdsBaseServiceImpl"

    func load() {
        adlog("AdsBaseServiceImpl.load")
    }
}

class AudioAdPiPCoordinatorServiceKill: ClassHook<NSObject> {
    typealias Group = AudioAdPiPCoordinatorServiceGroup
    static let targetName =
        "_TtC46Betamax_AudioAdPictureInPictureCoordinatorImpl41AudioAdPictureInPictureCoordinatorService"

    func load() {
        adlog("AudioAdPictureInPictureCoordinatorService.load")
    }
}

class AdsInstrumentationServiceKill: ClassHook<NSObject> {
    typealias Group = AdsInstrumentationServiceGroup
    static let targetName =
        "_TtC34AdsPlatform_AdsInstrumentationImpl29AdsInstrumentationServiceImpl"

    func load() {
        adlog("AdsInstrumentationServiceImpl.load")
    }
}

class AdsElementServiceKill: ClassHook<NSObject> {
    typealias Group = AdsElementServiceGroup
    static let targetName =
        "_TtC23AdsPlatform_ElementImpl18ElementServiceImpl"

    func load() {
        adlog("ElementServiceImpl.load")
    }
}

class RewardedAdFetchControllerServiceKill: ClassHook<NSObject> {
    typealias Group = RewardedAdFetchControllerServiceGroup
    static let targetName =
        "_TtC28AdsStandalone_RewardedAdImpl32RewardedAdFetchControllerService"

    func load() {
        adlog("RewardedAdFetchControllerService.load")
    }
}

class AdOnAppOpenServiceKill: ClassHook<NSObject> {
    typealias Group = AdOnAppOpenServiceGroup
    static let targetName =
        "_TtC29AdsStandalone_AdOnAppOpenImpl22AdOnAppOpenServiceImpl"

    func load() {
        adlog("AdOnAppOpenServiceImpl.load")
    }
}

class EmbeddedCTACardsServiceKill: ClassHook<NSObject> {
    typealias Group = EmbeddedCTACardsServiceGroup
    static let targetName =
        "_TtC32AdsEmbedded_EmbeddedCTACardsImpl23EmbeddedCTACardsService"

    func load() {
        adlog("EmbeddedCTACardsService.load")
    }
}

class EmbeddedPlaylistServiceKill: ClassHook<NSObject> {
    typealias Group = EmbeddedPlaylistServiceGroup
    static let targetName =
        "_TtC32AdsEmbedded_EmbeddedPlaylistImpl27EmbeddedPlaylistServiceImpl"

    func load() {
        adlog("EmbeddedPlaylistServiceImpl.load")
    }
}

class NativeAdsElementServiceKill: ClassHook<NSObject> {
    typealias Group = NativeAdsElementServiceGroup
    static let targetName =
        "_TtC21NativeAds_ElementImpl27NativeAdsElementServiceImpl"

    func load() {
        adlog("NativeAdsElementServiceImpl.load")
    }
}

class OnDemandAdEventLoggerServiceKill: ClassHook<NSObject> {
    typealias Group = OnDemandAdEventLoggerServiceGroup
    static let targetName =
        "_TtC28AdsStandalone_RewardedAdImpl28OnDemandAdEventLoggerService"

    func load() {
        adlog("OnDemandAdEventLoggerService.load")
    }
}

// HTML-backed brand-ad creative. NSObject-based with an internal cast:
// ElementUI classes have proven non-UIView on some 9.1.x builds.
class HtmlAdElementUIKill: ClassHook<NSObject> {
    typealias Group = ScrollFeedAdViewGroup
    static let targetName =
        "_TtC22AdsPlatform_ElementKit15HtmlAdElementUI"

    func didMoveToSuperview() {
        orig.didMoveToSuperview()
        guard let view = target as? UIView else { return }
        view.isHidden = true
        view.isUserInteractionEnabled = false
        hideAdCardHost(of: view)
        if view.superview != nil {
            adlog("HtmlAdElementUI")
        }
    }
}

// DSA ad-transparency overlay (AdsPlatform_DSAImpl) — ad-only surface.
class DSAMainViewKill: ClassHook<NSObject> {
    typealias Group = ScrollFeedAdViewGroup
    static let targetName =
        "_TtC19AdsPlatform_DSAImpl11DSAMainView"

    func didMoveToSuperview() {
        orig.didMoveToSuperview()
        guard let view = target as? UIView else { return }
        view.isHidden = true
        view.isUserInteractionEnabled = false
        if view.superview != nil {
            adlog("DSAMainView")
        }
    }
}

// In-stream audio ads (#198, #212). The player core does its HTTP through its
// own URLSession delegate, SPTCoreURLSessionDataDelegate, not through
// SPTDataLoaderService or HttpClientURLSession, so the /ads/ and /ad-logic/
// blocks in SpotifyResponsePatcher never see the core's ad-break requests
// (ads/v3/ads, ad-logic/prefetch, ad-logic/v3/config, ...). Cancelling at the
// response makes the core treat the ad fetch as failed and skip the break.
class CoreURLSessionAdsKill: ClassHook<NSObject> {
    typealias Group = CoreURLSessionAdsGroup
    static let targetName = "SPTCoreURLSessionDataDelegate"

    func URLSession(
        _ session: URLSession,
        dataTask task: URLSessionDataTask,
        didReceiveResponse response: URLResponse,
        completionHandler handler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        if let url = task.currentRequest?.url ?? task.originalRequest?.url, url.isAdRelated {
            adlog("core request \(url.host ?? "?")\(url.path)")
            handler(.cancel)
            return
        }
        orig.URLSession(session, dataTask: task, didReceiveResponse: response, completionHandler: handler)
    }
}

func activateEeveeAdBlockerExtended() {
    let loadSelector = Selector(("load"))
    let initSelector = Selector(("init"))

    let loadTargets: [(String, String, () -> Void)] = [
        (AdsServiceImplKill.targetName, "AdsServiceImpl", { AdsServiceImplGroup().activate() }),
        (InStreamAdsServiceKill.targetName, "InStreamAdsService", { InStreamAdsServiceGroup().activate() }),
        (EmbeddedNPVServiceImplKill.targetName, "EmbeddedNPVServiceImpl", { EmbeddedNPVServiceGroup().activate() }),
        (LeavebehindAdsBaseServiceKill.targetName, "LeavebehindAdsBaseService", { LeavebehindAdsBaseServiceGroup().activate() }),
        (LeavebehindAdsBaseInternalServiceKill.targetName, "LeavebehindAdsBaseInternalService", { LeavebehindAdsBaseInternalServiceGroup().activate() }),
        (SponsoredContextServiceKill.targetName, "AdsSponsoredContextServiceImpl", { SponsoredContextServiceGroup().activate() }),
        (SponsoredContextNPBAttachmentServiceKill.targetName, "AdsSponsoredContextNPBAttachmentServiceImpl", { SponsoredContextNPBAttachmentServiceGroup().activate() }),
        (SponsoredPlaylistHeaderServiceKill.targetName, "AdsSponsoredPlaylistHeaderServiceImpl", { SponsoredPlaylistHeaderServiceGroup().activate() }),
        (NativeAdsLoggerServiceImplKill.targetName, "NativeAdsLoggerServiceImpl", { NativeAdsLoggerServiceGroup().activate() }),
        (EmbeddedAdAdapterElementProviderKill.targetName, "EmbeddedAdAdapterElementProvider", { ScrollFeedAdControllerGroup().activate() }),
        (PlaylistAdControllerV2Kill.targetName, "PlaylistAdControllerV2", { ScrollFeedAdControllerGroup().activate() }),
        (PlaylistAdControllerImplKill.targetName, "PlaylistAdControllerImpl", { ScrollFeedAdControllerGroup().activate() }),
        (LeavebehindAdElementProviderKill.targetName, "LeavebehindAdElementProvider", { ScrollFeedAdControllerGroup().activate() }),
        (RealTimeAdControllerServiceKill.targetName, "RealTimeAdControllerServiceImpl", { RealTimeAdControllerServiceGroup().activate() }),
        (AdsBaseSwiftServiceKill.targetName, "AdsBaseSwiftServiceImpl", { AdsBaseSwiftServiceGroup().activate() }),
        (AdsBaseServiceKill.targetName, "AdsBaseServiceImpl", { AdsBaseServiceGroup().activate() }),
        (AudioAdPiPCoordinatorServiceKill.targetName, "AudioAdPictureInPictureCoordinatorService", { AudioAdPiPCoordinatorServiceGroup().activate() }),
        (AdsInstrumentationServiceKill.targetName, "AdsInstrumentationServiceImpl", { AdsInstrumentationServiceGroup().activate() }),
        (AdsElementServiceKill.targetName, "ElementServiceImpl", { AdsElementServiceGroup().activate() }),
        (RewardedAdFetchControllerServiceKill.targetName, "RewardedAdFetchControllerService", { RewardedAdFetchControllerServiceGroup().activate() }),
        (AdOnAppOpenServiceKill.targetName, "AdOnAppOpenServiceImpl", { AdOnAppOpenServiceGroup().activate() }),
        (EmbeddedCTACardsServiceKill.targetName, "EmbeddedCTACardsService", { EmbeddedCTACardsServiceGroup().activate() }),
        (EmbeddedPlaylistServiceKill.targetName, "EmbeddedPlaylistServiceImpl", { EmbeddedPlaylistServiceGroup().activate() }),
        (NativeAdsElementServiceKill.targetName, "NativeAdsElementServiceImpl", { NativeAdsElementServiceGroup().activate() }),
        (OnDemandAdEventLoggerServiceKill.targetName, "OnDemandAdEventLoggerService", { OnDemandAdEventLoggerServiceGroup().activate() }),
    ]

    var activated = 0
    for (className, label, activate) in loadTargets {
        guard let cls = findTweakClass(className) else {
            ablog("\(label)/load unavailable: class not registered yet")
            continue
        }
        guard class_getInstanceMethod(cls, loadSelector) != nil else {
            ablog("\(label)/load unavailable: no load selector on \(NSStringFromClass(cls))")
            continue
        }
        activate()
        activated += 1
        ablog("\(label) hook activated")
    }

    if let cls = findTweakClass(SponsoredCtxAttachmentProbe.targetName),
       class_getInstanceMethod(cls, initSelector) != nil {
        SponsoredCtxAttachmentGroup().activate()
        activated += 1
        ablog("SponsoredCtxAttachment hook activated")
    } else {
        ablog("SponsoredCtxAttachment/init unavailable; skipping")
    }

    let viewSelector = Selector(("didMoveToSuperview"))
    if let cls = findTweakClass(SponsoredPlaylistHeaderViewKill.targetName) as? UIView.Type,
       class_getInstanceMethod(cls, viewSelector) != nil {
        SponsoredPlaylistHeaderViewGroup().activate()
        activated += 1
        ablog("SponsoredPlaylistHeader view fallback activated")
    } else {
        ablog("SponsoredPlaylistHeader view unavailable; skipping")
    }

    // Scroll-feed ad card (9.1.8x scrollsita): view-level hide + service-level
    // starvation. Both runtime-gated so older builds degrade gracefully.
    // Orion rejects this class as non-UIView (9.1.84), so the NSObject hook
    // below attaches only if a view-compatible method actually exists.
    if let cls = findTweakClass(EmbeddedAdAdapterElementUIKill.targetName),
       class_getInstanceMethod(cls, viewSelector) != nil {
        ScrollFeedAdViewGroup().activate()
        activated += 1
        ablog("EmbeddedAdAdapterElementUI (scroll-feed ad) activated")
    } else {
        ablog("EmbeddedAdAdapterElementUI unavailable; skipping")
    }

    if let cls = findTweakClass(EmbeddedCTAElementsServiceImplKill.targetName),
       class_getInstanceMethod(cls, loadSelector) != nil {
        ScrollFeedAdServiceGroup().activate()
        activated += 1
        ablog("EmbeddedCTAElementsServiceImpl activated")
    } else {
        ablog("EmbeddedCTAElementsServiceImpl unavailable; skipping")
    }

    if let cls = findTweakClass(EmbeddedAdControllerServiceImplKill.targetName),
       class_getInstanceMethod(cls, loadSelector) != nil {
        ScrollFeedAdControllerGroup().activate()
        activated += 1
        ablog("EmbeddedAdControllerServiceImpl activated")
    } else {
        ablog("EmbeddedAdControllerServiceImpl unavailable; skipping")
    }

    if let cls = findTweakClass(HtmlAdElementUIKill.targetName),
       class_getInstanceMethod(cls, viewSelector) != nil {
        ScrollFeedAdViewGroup().activate()
        activated += 1
        ablog("HtmlAdElementUI fallback activated")
    } else {
        ablog("HtmlAdElementUI unavailable; skipping")
    }

    let appearSelector = Selector(("viewDidAppear:"))
    if let cls = findTweakClass(AdOnAppOpenScreenKill.targetName) as? UIViewController.Type,
       class_getInstanceMethod(cls, appearSelector) != nil {
        AdOnAppOpenScreenGroup().activate()
        activated += 1
        ablog("AdOnAppOpenViewController screen kill activated")
    } else {
        ablog("AdOnAppOpenViewController unavailable; skipping")
    }

    if let cls = findTweakClass(InterruptingVideoAdScreenKill.targetName) as? UIViewController.Type,
       class_getInstanceMethod(cls, appearSelector) != nil {
        InterruptingVideoAdScreenGroup().activate()
        activated += 1
        ablog("InterruptingVideoAdContainerViewController screen kill activated")
    } else {
        ablog("InterruptingVideoAdContainerViewController unavailable; skipping")
    }

    if let cls = findTweakClass(DSAMainViewKill.targetName),
       class_getInstanceMethod(cls, viewSelector) != nil {
        ScrollFeedAdViewGroup().activate()
        activated += 1
        ablog("DSAMainView fallback activated")
    } else {
        ablog("DSAMainView unavailable; skipping")
    }

    let responseSelector = Selector(("URLSession:dataTask:didReceiveResponse:completionHandler:"))
    if let cls = findTweakClass(CoreURLSessionAdsKill.targetName),
       class_getInstanceMethod(cls, responseSelector) != nil {
        CoreURLSessionAdsGroup().activate()
        activated += 1
        ablog("SPTCoreURLSessionDataDelegate ad-request block activated")
    } else {
        ablog("SPTCoreURLSessionDataDelegate unavailable; skipping")
    }

    ablog("activated \(activated)/\(loadTargets.count + 8) compatible extended hooks")
}
