#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <os/lock.h>
#import <stdatomic.h>
#import "Tweak.h"

// Adaptive System Light / Dark Theme Engine for EeveeSpotifyReincarnated.
// Supports 0 = System (auto-follow iOS appearance), 1 = Light (white), 2 = Dark (stock/AMOLED).
// Losslessly caches original Spotify dark colors per view/layer so toggling back to dark restores everything cleanly.

static atomic_int gAppearanceMode = 0; // 0 = System, 1 = Light, 2 = Dark
static atomic_bool gIsLightTheme = false;
static atomic_bool gHasEverAppliedLightTheme = false;
static atomic_bool gLiquidGlassTabBarActive = false;
static atomic_bool gLiquidGlassNowPlayingBarActive = false;
static atomic_uint_fast64_t gThemeGeneration = 1;
static BOOL gThemeApplying = NO;
static NSInteger gInViewDidLoadDepth = 0;

static Class gEncoreIconCls = Nil;
static BOOL gEncoreIconHooked = NO;
static IMP gBaseStatusBarStyleIMP = NULL;
static CFMutableSetRef gHookedStatusBarClasses = NULL;

static CGColorSpaceRef sDeviceRGBSpace = NULL;
static CGColorSpaceRef sSRGBSpace = NULL;
static UITraitCollection *sLightTrait = nil;
static UITraitCollection *sDarkTrait = nil;

static Class sUIGlassEffectCls = Nil;
static Class sUICornerConfigCls = Nil;
static Class sCAFilterCls = Nil;

static SEL sSelForegroundColor = NULL;
static SEL sSelSetForegroundColor = NULL;
static SEL sSelActiveForegroundColor = NULL;
static SEL sSelSetActiveForegroundColor = NULL;
static SEL sSelIsActive = NULL;
static SEL sSelSetIsActive = NULL;
static SEL sSelSetIcon = NULL;
static SEL sSelCornerConfiguration = NULL;
static SEL sSelSetCornerConfiguration = NULL;
static SEL sSelCapsuleConfiguration = NULL;
static SEL sSelEffectWithStyle = NULL;
static SEL sSelFilterWithType = NULL;
static SEL sSelValueWithCAColorMatrix = NULL;

typedef NS_OPTIONS(uint64_t, EeveeClassFlags) {
    EeveeClsFlagChecked           = 1ULL << 0,
    EeveeClsFlagOwnView           = 1ULL << 1,
    EeveeClsFlagNowPlayingBar     = 1ULL << 2,
    EeveeClsFlagUIKitInternal     = 1ULL << 3,
    EeveeClsFlagProtectedDark     = 1ULL << 4,
    EeveeClsFlagEeveeSettings     = 1ULL << 5,
    EeveeClsFlagLightModalSheetVC = 1ULL << 6,
    EeveeClsFlagStockTabBar       = 1ULL << 7,
    EeveeClsFlagSystemGlassSheet  = 1ULL << 8,
    EeveeClsFlagSheetOrModal      = 1ULL << 9,
    EeveeClsFlagBrowseCard        = 1ULL << 10,
    EeveeClsFlagBrowsePage        = 1ULL << 11,
    EeveeClsFlagHeaderGradient    = 1ULL << 12,
    EeveeClsFlagPillOrCard        = 1ULL << 13,
    EeveeClsFlagToolbarChip       = 1ULL << 14,
    EeveeClsFlagChipNamed         = 1ULL << 15,
    EeveeClsFlagEncoreButton      = 1ULL << 16,
    EeveeClsFlagTintControlNamed  = 1ULL << 17,
    EeveeClsFlagUITabBarInternal  = 1ULL << 18,
    EeveeClsFlagMetalOrVideoLayer = 1ULL << 19,
    EeveeClsFlagHeaderOrShadow    = 1ULL << 20,
    EeveeClsFlagSettingsButton    = 1ULL << 21,
    EeveeClsFlagEncore3Box        = 1ULL << 22,
    EeveeClsFlagDevicePickerHost  = 1ULL << 23,
    EeveeClsFlagDimming           = 1ULL << 24,
    EeveeClsFlagBackdrop          = 1ULL << 25,
    EeveeClsFlagBackgroundLayer   = 1ULL << 26,
    EeveeClsFlagFullscreen        = 1ULL << 27,
    EeveeClsFlagAVPlayerLayer     = 1ULL << 28,
    EeveeClsFlagGradientViewOnly  = 1ULL << 29,
    EeveeClsFlagInterceptedBG     = 1ULL << 30,
    EeveeClsFlagPinned            = 1ULL << 31,
    EeveeClsFlagInvertPageHost    = 1ULL << 32,
};

typedef NS_OPTIONS(uint64_t, EeveeFrameTopoFlags) {
    EeveeTopoOwnKnown      = 1ULL << 0,
    EeveeTopoOwnYes        = 1ULL << 1,
    EeveeTopoNPBKnown      = 1ULL << 2,
    EeveeTopoNPBYes        = 1ULL << 3,
    EeveeTopoVisTabKnown   = 1ULL << 4,
    EeveeTopoVisTabYes     = 1ULL << 5,
    EeveeTopoHidTabKnown   = 1ULL << 6,
    EeveeTopoHidTabYes     = 1ULL << 7,
    EeveeTopoSkipKnown     = 1ULL << 8,
    EeveeTopoSkipYes       = 1ULL << 9,
    EeveeTopoSkipProtDark  = 1ULL << 10,
    EeveeTopoSheetKnown    = 1ULL << 11,
    EeveeTopoSheetYes      = 1ULL << 12,
};

typedef NS_OPTIONS(uint64_t, EeveeFrameSurfaceFlags) {
    EeveeSurfOverColoredKnown   = 1ULL << 0,
    EeveeSurfOverColoredYes     = 1ULL << 1,
    EeveeSurfPromoKnown         = 1ULL << 2,
    EeveeSurfPromoYes           = 1ULL << 3,
    EeveeSurfMediaKnown         = 1ULL << 4,
    EeveeSurfMediaYes           = 1ULL << 5,
    EeveeSurfBrowseKnown        = 1ULL << 6,
    EeveeSurfBrowseYes          = 1ULL << 7,
    EeveeSurfHasLabelKnown      = 1ULL << 8,
    EeveeSurfHasLabelYes        = 1ULL << 9,
    EeveeSurfSubtreePhotoKnown  = 1ULL << 10,
    EeveeSurfSubtreePhotoYes    = 1ULL << 11,
    EeveeSurfSubtreeDarkKnown   = 1ULL << 12,
    EeveeSurfSubtreeDarkYes     = 1ULL << 13,
    EeveeSurfCellPromoKnown     = 1ULL << 14,
    EeveeSurfCellPromoYes       = 1ULL << 15,
    EeveeSurfHighSatKnown       = 1ULL << 16,
    EeveeSurfHighSatYes         = 1ULL << 17,
    EeveeSurfPreservedDarkKnown = 1ULL << 18,
    EeveeSurfPreservedDarkYes   = 1ULL << 19,
    EeveeSurfGlassNPBKnown      = 1ULL << 20,
    EeveeSurfGlassNPBYes        = 1ULL << 21,
    EeveeSurfCellRotatedKnown   = 1ULL << 22,
    EeveeSurfCellRotatedYes     = 1ULL << 23,
};

static CFMutableDictionaryRef sClassFlagsDict = NULL;
static os_unfair_lock sClassFlagsLock = OS_UNFAIR_LOCK_INIT;
static CFMutableDictionaryRef sFrameTopoDict = NULL;
static CFMutableDictionaryRef sFrameSurfaceDict = NULL;
static BOOL sFrameObserverInstalled = NO;

static char kOwnViewKey;
static char kOrigBgColorKey;
static char kOrigWindowBgColorKey;
static char kOrigLayerBgKey;
static char kOrigTextColorKey;
static char kOrigAttrTextKey;
static char kOrigFontKey;
static char kOrigTintColorKey;
static char kOrigBtnTitleColorKey;
static char kOrigBtnAttrTitleKey;
static char kOrigBtnCfgFgKey;
static char kOrigBtnCfgBgKey;
static char kOrigBtnCfgBgViewKey;
static char kOrigBtnCfgImageKey;
static char kOrigBtnCfgAttrTitleKey;
static char kOrigImageKey;
static char kOrigBtnImgSelectedKey;
static char kOrigBtnImgHighlightedKey;
static char kOrigIconFgKey;
static char kOrigIconActiveFgKey;
static char kOrigGradColorsKey;
static char kOrigBorderColorKey;
static char kOrigShadowOpacityKey;
static char kOrigShapeFillKey;
static char kOrigShapeStrokeKey;
static char kOrigShapeAnimsKey;
static char kIsWhiteIconCacheKey;
static char kIsDarkSurfaceImageCacheKey;
static char kVCThemeGenKey;
static char kViewThemeGenKey;
static char kOrigOverrideStyleKey;
static char kOrigVisualEffectKey;
static char kOrigCornerConfigKey;
static char kOrigVEContentBgKey;
static char kAppliedInvertFilterKey;
static char kOrigKeyboardAppearanceKey;
static char kOrigDefaultTextAttrsKey;
static char kOrigTypingAttrsKey;
static char kOrigLayerContentsKey;
static char kSampledCardBgCacheKey;
static char kPendingCardResyncKey;
static char kPendingChipResyncKey;
static char kLastSyncedCardContentsKey;
static char kCellLayoutSyncKey;
static char kPendingHeaderResyncKey;

static NSString * const kEeveeAppearanceChangedNotification = @"EeveeAppearanceChanged";
static NSString * const kLastObservedSystemStyleDefaultsKey = @"eeveeLastObservedSystemStyle";

static void EeveeApplyThemeToSingleView(UIView *v);
static void EeveeRefreshThemeAcrossAllWindows(BOOL animated);
static void syncSystemThemeIfChanged(BOOL animated);
static void syncWindowBackground(UIWindow *w);
static void installEncoreIconHooksIfNeeded(void);
static void installStockTabBarInteractionHookIfNeeded(void);
static BOOL isSheetOrModalContainerView(UIView *v);
static UIView * _Nullable enclosingSheetContainer(UIView *v);
static BOOL isSheetBackdropCanvas(UIView * _Nullable view, CGSize sz);
static BOOL isInsideSheetContainer(UIView *v);
static BOOL viewHasHighSatBg(UIView *u);
static BOOL isInsideDarkOrColoredPromoCard(UIView *v);
static BOOL looksLikeStandaloneLightPageChip(UIView * _Nullable view, CGSize size);
static void schedulePromoCardSubtreeResync(UIView * _Nullable view);
static BOOL isNowPlayingBarClassNameCStr(const char *raw);
static BOOL isProtectedDarkClassNameCStr(const char *raw);
static BOOL isEeveeSwiftUISettingsClassNameCStr(const char *raw);
static BOOL isLightModalSheetVCNameCStr(const char *raw);

static void initStaticCachesOnce(void) {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        sDeviceRGBSpace = CGColorSpaceCreateDeviceRGB();
        sSRGBSpace = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
        if (@available(iOS 13.0, *)) {
            sLightTrait = [UITraitCollection traitCollectionWithUserInterfaceStyle:UIUserInterfaceStyleLight];
            sDarkTrait = [UITraitCollection traitCollectionWithUserInterfaceStyle:UIUserInterfaceStyleDark];
            sUIGlassEffectCls = NSClassFromString(@"UIGlassEffect");
            sUICornerConfigCls = NSClassFromString(@"UICornerConfiguration");
        }
        sCAFilterCls = NSClassFromString(@"CAFilter");
        sSelForegroundColor = NSSelectorFromString(@"foregroundColor");
        sSelSetForegroundColor = NSSelectorFromString(@"setForegroundColor:");
        sSelActiveForegroundColor = NSSelectorFromString(@"activeForegroundColor");
        sSelSetActiveForegroundColor = NSSelectorFromString(@"setActiveForegroundColor:");
        sSelIsActive = NSSelectorFromString(@"isActive");
        sSelSetIsActive = NSSelectorFromString(@"setIsActive:");
        sSelSetIcon = NSSelectorFromString(@"setIcon:");
        sSelCornerConfiguration = NSSelectorFromString(@"cornerConfiguration");
        sSelSetCornerConfiguration = NSSelectorFromString(@"setCornerConfiguration:");
        sSelCapsuleConfiguration = NSSelectorFromString(@"capsuleConfiguration");
        sSelEffectWithStyle = NSSelectorFromString(@"effectWithStyle:");
        sSelFilterWithType = NSSelectorFromString(@"filterWithType:");
        sSelValueWithCAColorMatrix = NSSelectorFromString(@"valueWithCAColorMatrix:");

        CFDictionaryKeyCallBacks keyCB = { 0, NULL, NULL, NULL, NULL, NULL };
        CFDictionaryValueCallBacks valCB = { 0, NULL, NULL, NULL, NULL };
        sClassFlagsDict = CFDictionaryCreateMutable(kCFAllocatorDefault, 256, &keyCB, &valCB);
    });
}

static void ensureFrameCacheInitialized(void) {
    if (!NSThread.isMainThread) return;
    if (!sFrameTopoDict) {
        CFDictionaryKeyCallBacks keyCB = { 0, NULL, NULL, NULL, NULL, NULL };
        CFDictionaryValueCallBacks valCB = { 0, NULL, NULL, NULL, NULL };
        sFrameTopoDict = CFDictionaryCreateMutable(kCFAllocatorDefault, 256, &keyCB, &valCB);
        sFrameSurfaceDict = CFDictionaryCreateMutable(kCFAllocatorDefault, 256, &keyCB, &valCB);
    }
    if (!sFrameObserverInstalled) {
        sFrameObserverInstalled = YES;
        CFRunLoopObserverRef obs = CFRunLoopObserverCreateWithHandler(
            kCFAllocatorDefault,
            kCFRunLoopBeforeWaiting | kCFRunLoopExit,
            true,
            0,
            ^(CFRunLoopObserverRef observer, CFRunLoopActivity activity) {
                (void)observer;
                (void)activity;
                if (sFrameTopoDict && CFDictionaryGetCount(sFrameTopoDict) > 0) {
                    CFDictionaryRemoveAllValues(sFrameTopoDict);
                }
                if (sFrameSurfaceDict && CFDictionaryGetCount(sFrameSurfaceDict) > 0) {
                    CFDictionaryRemoveAllValues(sFrameSurfaceDict);
                }
            }
        );
        if (obs) {
            CFRunLoopAddObserver(CFRunLoopGetMain(), obs, kCFRunLoopCommonModes);
            CFRelease(obs);
        }
    }
}

static inline void invalidateFrameSurfaceCache(void) {
    if (NSThread.isMainThread && sFrameSurfaceDict && CFDictionaryGetCount(sFrameSurfaceDict) > 0) {
        CFDictionaryRemoveAllValues(sFrameSurfaceDict);
    }
}

static inline void invalidateFrameCacheForView(UIView *v) {
    if (!v || !NSThread.isMainThread) return;
    if (sFrameTopoDict) CFDictionaryRemoveValue(sFrameTopoDict, (__bridge const void *)v);
    if (sFrameSurfaceDict) CFDictionaryRemoveValue(sFrameSurfaceDict, (__bridge const void *)v);
}

static inline void invalidateAllFrameCaches(void) {
    if (!NSThread.isMainThread) return;
    if (sFrameTopoDict && CFDictionaryGetCount(sFrameTopoDict) > 0) CFDictionaryRemoveAllValues(sFrameTopoDict);
    if (sFrameSurfaceDict && CFDictionaryGetCount(sFrameSurfaceDict) > 0) CFDictionaryRemoveAllValues(sFrameSurfaceDict);
}

static inline uint64_t getFrameTopoFlags(UIView *v) {
    if (!v || !NSThread.isMainThread || !sFrameTopoDict) return 0;
    const void *val = NULL;
    if (CFDictionaryGetValueIfPresent(sFrameTopoDict, (__bridge const void *)v, &val)) {
        return (uint64_t)(uintptr_t)val;
    }
    return 0;
}

static inline void setFrameTopoFlags(UIView *v, uint64_t flags) {
    if (!v || !v.window || !NSThread.isMainThread) return;
    ensureFrameCacheInitialized();
    if (!sFrameTopoDict) return;
    if (CFDictionaryGetCount(sFrameTopoDict) >= 4096) {
        CFDictionaryRemoveAllValues(sFrameTopoDict);
    }
    uint64_t existing = getFrameTopoFlags(v);
    CFDictionarySetValue(sFrameTopoDict, (__bridge const void *)v, (const void *)(uintptr_t)(existing | flags));
}

static inline uint64_t getFrameSurfaceFlags(UIView *v) {
    if (!v || !NSThread.isMainThread || !sFrameSurfaceDict) return 0;
    const void *val = NULL;
    if (CFDictionaryGetValueIfPresent(sFrameSurfaceDict, (__bridge const void *)v, &val)) {
        return (uint64_t)(uintptr_t)val;
    }
    return 0;
}

static inline void setFrameSurfaceFlags(UIView *v, uint64_t flags) {
    if (!v || !v.window || !NSThread.isMainThread) return;
    ensureFrameCacheInitialized();
    if (!sFrameSurfaceDict) return;
    if (CFDictionaryGetCount(sFrameSurfaceDict) >= 4096) {
        CFDictionaryRemoveAllValues(sFrameSurfaceDict);
    }
    uint64_t existing = getFrameSurfaceFlags(v);
    CFDictionarySetValue(sFrameSurfaceDict, (__bridge const void *)v, (const void *)(uintptr_t)(existing | flags));
}

static uint64_t computeClassFlags(Class cls) {
    uint64_t flags = EeveeClsFlagChecked;
    const char *raw = class_getName(cls);
    if (!raw) return flags;

    if (strncmp(raw, "EeveeBG_", 8) == 0) {
        flags |= EeveeClsFlagInterceptedBG;
        return flags;
    }
    if (strncmp(raw, "EeveePin_", 9) == 0) {
        flags |= EeveeClsFlagPinned;
        return flags;
    }

    if (strncmp(raw, "_UI", 3) == 0 || strncmp(raw, "UI", 2) == 0 ||
        strstr(raw, "TextLayout") != NULL || strstr(raw, "TextCanvas") != NULL) {
        flags |= EeveeClsFlagUIKitInternal;
    }

    if (strstr(raw, "GlassSystemTabBar") != NULL ||
        strstr(raw, "GlassCollapsedDockOverlayView") != NULL ||
        strstr(raw, "GlassCircleButton") != NULL ||
        strstr(raw, "TabBarEditorView") != NULL ||
        strstr(raw, "CoverBackdrop") != NULL ||
        strstr(raw, "HeroCover") != NULL ||
        strstr(raw, "PlaylistActionRow") != NULL) {
        flags |= EeveeClsFlagOwnView;
    }

    if (isNowPlayingBarClassNameCStr(raw)) flags |= EeveeClsFlagNowPlayingBar;
    if (isProtectedDarkClassNameCStr(raw)) flags |= EeveeClsFlagProtectedDark;
    if (isEeveeSwiftUISettingsClassNameCStr(raw)) flags |= EeveeClsFlagEeveeSettings;
    if (isLightModalSheetVCNameCStr(raw)) flags |= EeveeClsFlagLightModalSheetVC;

    if (strstr(raw, "NavigationUI_TabBarImpl") != NULL && strstr(raw, "TabBarView") != NULL) {
        flags |= EeveeClsFlagStockTabBar;
    }

    if (strstr(raw, "UIDropShadowView") != NULL ||
        strstr(raw, "_UIDropShadowClippingView") != NULL ||
        strstr(raw, "_UIPopoverView") != NULL ||
        strstr(raw, "UISheetPresentation") != NULL) {
        flags |= (EeveeClsFlagSystemGlassSheet | EeveeClsFlagSheetOrModal);
    } else if (strstr(raw, "SheetContainer") != NULL ||
               strstr(raw, "BottomSheet") != NULL ||
               strstr(raw, "NavigationUI_Sheet") != NULL) {
        flags |= EeveeClsFlagSheetOrModal;
    }

    if (strstr(raw, "BrowseStructure") != NULL ||
        strstr(raw, "BrowseCategory") != NULL ||
        strstr(raw, "CategoryCard") != NULL ||
        strstr(raw, "GenreCard") != NULL) {
        flags |= EeveeClsFlagBrowseCard;
    }
    if (strstr(raw, "Browse_BrowsePageImpl") != NULL ||
        strstr(raw, "Browse_Category") != NULL ||
        strstr(raw, "BrowseCategory") != NULL) {
        flags |= EeveeClsFlagBrowsePage;
    }

    if (strstr(raw, "GradientView") != NULL) {
        flags |= (EeveeClsFlagGradientViewOnly | EeveeClsFlagHeaderGradient);
    } else if (strstr(raw, "HeaderGradient") != NULL ||
               strstr(raw, "HeaderBackground") != NULL ||
               strstr(raw, "BackdropGradient") != NULL) {
        flags |= EeveeClsFlagHeaderGradient;
    }

    if (strstr(raw, "Button") != NULL || strstr(raw, "Card") != NULL ||
        strstr(raw, "Pill") != NULL || strstr(raw, "Chip") != NULL ||
        strstr(raw, "Box") != NULL || strstr(raw, "Tile") != NULL ||
        strstr(raw, "Shortcut") != NULL || strstr(raw, "Toggle") != NULL) {
        flags |= EeveeClsFlagPillOrCard;
    }

    if (strstr(raw, "ToolbarChipControl") != NULL ||
        strstr(raw, "ToolbarChipCell") != NULL ||
        strstr(raw, "Toolbar_ChipKit") != NULL ||
        strstr(raw, "FilterChip") != NULL ||
        strstr(raw, "ChipControl") != NULL ||
        strstr(raw, "ChipCell") != NULL ||
        strstr(raw, "ChipView") != NULL ||
        strstr(raw, "ChipKit") != NULL ||
        strstr(raw, "SearchFilter") != NULL ||
        strstr(raw, "PillChip") != NULL) {
        flags |= EeveeClsFlagToolbarChip;
    }

    if (strstr(raw, "Chip") != NULL ||
        strstr(raw, "Pill") != NULL ||
        strstr(raw, "Filter") != NULL ||
        strstr(raw, "Tag") != NULL) {
        flags |= EeveeClsFlagChipNamed;
    }

    if (strstr(raw, "Encore6Button") != NULL ||
        strstr(raw, "Encore_ButtonKit") != NULL ||
        strstr(raw, "Button") != NULL) {
        flags |= EeveeClsFlagEncoreButton;
    }

    if (strstr(raw, "Header") != NULL || strstr(raw, "Toolbar") != NULL ||
        strstr(raw, "BarButton") != NULL || strstr(raw, "Navigation") != NULL ||
        strstr(raw, "Curation") != NULL || strstr(raw, "ActionButton") != NULL) {
        flags |= EeveeClsFlagTintControlNamed;
    }

    if (strstr(raw, "_UITabBar") != NULL || strstr(raw, "_UILiquidLens") != NULL) {
        flags |= EeveeClsFlagUITabBarInternal;
    }
    if (strstr(raw, "Metal") != NULL || strstr(raw, "AVPlayer") != NULL || strstr(raw, "Video") != NULL) {
        flags |= EeveeClsFlagMetalOrVideoLayer;
    }
    if (strstr(raw, "AVPlayerLayer") != NULL) {
        flags |= EeveeClsFlagAVPlayerLayer;
    }
    if (strstr(raw, "YourLibraryHeader") != NULL || strstr(raw, "Shadow") != NULL) {
        flags |= EeveeClsFlagHeaderOrShadow;
    }
    if (strstr(raw, "SettingsButton") != NULL || strstr(raw, "Logout") != NULL) {
        flags |= EeveeClsFlagSettingsButton;
    }
    if (strstr(raw, "Encore3Box") != NULL) {
        flags |= EeveeClsFlagEncore3Box;
    }
    if (strstr(raw, "_UIHostingView") != NULL && strstr(raw, "DevicePickerElementView") != NULL) {
        flags |= EeveeClsFlagDevicePickerHost;
    }
    if (strstr(raw, "_UIHostingView") != NULL && strstr(raw, "PlaylistsProfileVisibilityContentView") != NULL) {
        flags |= EeveeClsFlagInvertPageHost;
    }
    if (strstr(raw, "Dimming") != NULL) flags |= EeveeClsFlagDimming;
    if (strstr(raw, "Backdrop") != NULL) flags |= EeveeClsFlagBackdrop;
    if (strstr(raw, "BackgroundLayer") != NULL) flags |= EeveeClsFlagBackgroundLayer;
    if (strstr(raw, "Fullscreen") != NULL) flags |= EeveeClsFlagFullscreen;

    return flags;
}

static inline uint64_t getClassFlags(Class _Nullable cls) {
    if (!cls) return 0;
    initStaticCachesOnce();
    os_unfair_lock_lock(&sClassFlagsLock);
    const void *val = NULL;
    BOOL hit = sClassFlagsDict && CFDictionaryGetValueIfPresent(sClassFlagsDict, (__bridge const void *)cls, &val);
    os_unfair_lock_unlock(&sClassFlagsLock);
    if (hit) return (uint64_t)(uintptr_t)val;

    uint64_t computed = computeClassFlags(cls);
    os_unfair_lock_lock(&sClassFlagsLock);
    if (sClassFlagsDict) {
        CFDictionarySetValue(sClassFlagsDict, (__bridge const void *)cls, (const void *)(uintptr_t)computed);
    }
    os_unfair_lock_unlock(&sClassFlagsLock);
    return computed;
}

#pragma mark - Helpers & Guards

static uint64_t currentThemeGeneration(void) {
    return (uint64_t)atomic_load_explicit(&gThemeGeneration, memory_order_relaxed);
}

uint64_t EeveeCurrentThemeGeneration(void) {
    return currentThemeGeneration();
}

static uint64_t bumpThemeGeneration(void) {
    invalidateAllFrameCaches();
    return (uint64_t)atomic_fetch_add_explicit(&gThemeGeneration, 1, memory_order_relaxed) + 1;
}

static inline void markLightThemeApplied(void) {
    atomic_store_explicit(&gHasEverAppliedLightTheme, true, memory_order_relaxed);
}

void EeveeMarkGlassOwnView(UIView *view) {
    if (!view) return;
    objc_setAssociatedObject(view, &kOwnViewKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    invalidateFrameCacheForView(view);
}

static BOOL isMarkedOwnView(UIView *v) {
    return v && objc_getAssociatedObject(v, &kOwnViewKey) != nil;
}

static BOOL isInsideOwnView(UIView *v) {
    if (!v) return NO;
    uint64_t cached = getFrameTopoFlags(v);
    if (cached & EeveeTopoOwnKnown) {
        return (cached & EeveeTopoOwnYes) != 0;
    }
    UIView *cur = v;
    int guard = 0;
    BOOL found = NO;
    while (cur && guard++ < 12) {
        if (cur != v) {
            uint64_t ancFlags = getFrameTopoFlags(cur);
            if (ancFlags & EeveeTopoOwnKnown) {
                if (ancFlags & EeveeTopoOwnYes) {
                    found = YES;
                    break;
                }
            }
        }
        if (isMarkedOwnView(cur) || (getClassFlags(cur.class) & EeveeClsFlagOwnView) != 0) {
            found = YES;
            break;
        }
        cur = cur.superview;
    }
    setFrameTopoFlags(v, EeveeTopoOwnKnown | (found ? EeveeTopoOwnYes : 0));
    return found;
}

static BOOL isLayerInterceptedBG(CALayer *layer) {
    if (!layer) return NO;
    return (getClassFlags(object_getClass(layer)) & EeveeClsFlagInterceptedBG) != 0;
}

static BOOL isObjectPinned(id obj) {
    if (!obj) return NO;
    return (getClassFlags(object_getClass(obj)) & EeveeClsFlagPinned) != 0;
}

static UIView * _Nullable ownerViewForLayer(CALayer *layer) {
    CALayer *cur = layer;
    for (int k = 0; cur && k < 16; k++) {
        id del = cur.delegate;
        if ([del isKindOfClass:UIView.class]) {
            return (UIView *)del;
        }
        cur = cur.superlayer;
    }
    return nil;
}

static void persistObservedSystemStyle(UIUserInterfaceStyle style) {
    if (style != UIUserInterfaceStyleLight && style != UIUserInterfaceStyleDark) return;
    static UIUserInterfaceStyle sLastSaved = UIUserInterfaceStyleUnspecified;
    if (sLastSaved == style) return;
    sLastSaved = style;
    [NSUserDefaults.standardUserDefaults setInteger:(NSInteger)style forKey:kLastObservedSystemStyleDefaultsKey];
}

static UIUserInterfaceStyle currentSystemInterfaceStyleForWindow(UIWindow * _Nullable hintWindow) {
    if (@available(iOS 13.0, *)) {
        // 1. Authoritative live OS style: connected UIWindowScene (hintWindow's scene first).
        // Never trust detached windows (windowScene == nil) or pre-UIApplicationMain UIScreen traits,
        // which can report a stale Dark default during cold launch and clobber our persisted Light state!
        if (hintWindow && hintWindow.windowScene) {
            UIWindowScene *hws = hintWindow.windowScene;
            UIUserInterfaceStyle hst = hws.traitCollection.userInterfaceStyle;
            if (hst == UIUserInterfaceStyleLight || hst == UIUserInterfaceStyleDark) {
                persistObservedSystemStyle(hst);
                return hst;
            }
            if (hintWindow.overrideUserInterfaceStyle == UIUserInterfaceStyleUnspecified) {
                UIUserInterfaceStyle wt = hintWindow.traitCollection.userInterfaceStyle;
                if (wt == UIUserInterfaceStyleLight || wt == UIUserInterfaceStyleDark) {
                    persistObservedSystemStyle(wt);
                    return wt;
                }
            }
        }
        UIApplication *app = UIApplication.sharedApplication;
        if (app) {
            for (UIScene *scene in app.connectedScenes) {
                if (![scene isKindOfClass:UIWindowScene.class]) continue;
                UIWindowScene *ws = (UIWindowScene *)scene;
                UIUserInterfaceStyle st = ws.traitCollection.userInterfaceStyle;
                if (st == UIUserInterfaceStyleLight || st == UIUserInterfaceStyleDark) {
                    persistObservedSystemStyle(st);
                    return st;
                }
                for (UIWindow *w in ws.windows) {
                    if (w.overrideUserInterfaceStyle == UIUserInterfaceStyleUnspecified) {
                        UIUserInterfaceStyle wst = w.traitCollection.userInterfaceStyle;
                        if (wst == UIUserInterfaceStyleLight || wst == UIUserInterfaceStyleDark) {
                            persistObservedSystemStyle(wst);
                            return wst;
                        }
                    }
                }
            }
        }
        // 2. Cold-launch phase (before any UIWindowScene connects): prefer the last authoritative
        // OS style observed from a live UIWindowScene over uninitialized UIScreen/detached-window traits.
        NSInteger saved = [NSUserDefaults.standardUserDefaults integerForKey:kLastObservedSystemStyleDefaultsKey];
        if (saved == UIUserInterfaceStyleLight || saved == UIUserInterfaceStyleDark) {
            return (UIUserInterfaceStyle)saved;
        }
        // 3. First-ever launch fallback (do NOT persist unverified pre-scene traits to UserDefaults).
        UIUserInterfaceStyle screenStyle = UIScreen.mainScreen.traitCollection.userInterfaceStyle;
        if (screenStyle == UIUserInterfaceStyleLight || screenStyle == UIUserInterfaceStyleDark) {
            return screenStyle;
        }
        UIUserInterfaceStyle currentTraitStyle = UITraitCollection.currentTraitCollection.userInterfaceStyle;
        if (currentTraitStyle == UIUserInterfaceStyleLight || currentTraitStyle == UIUserInterfaceStyleDark) {
            return currentTraitStyle;
        }
    }
    return UIUserInterfaceStyleDark;
}

static BOOL computeShouldUseLightThemeForWindow(NSInteger mode, UIWindow * _Nullable hintWindow) {
    if (mode == 1) return YES;
    if (mode == 2) return NO;
    return currentSystemInterfaceStyleForWindow(hintWindow) == UIUserInterfaceStyleLight;
}

static BOOL computeShouldUseLightTheme(NSInteger mode) {
    return computeShouldUseLightThemeForWindow(mode, nil);
}

NSInteger EeveeGetAppearanceMode(void) {
    return (NSInteger)atomic_load_explicit(&gAppearanceMode, memory_order_relaxed);
}

BOOL EeveeIsLightThemeActive(void) {
    return atomic_load_explicit(&gIsLightTheme, memory_order_relaxed) ? YES : NO;
}

static UIUserInterfaceStyle EeveeTargetInterfaceStyle(void) {
    return EeveeIsLightThemeActive() ? UIUserInterfaceStyleLight : UIUserInterfaceStyleDark;
}

NSInteger EeveeTargetInterfaceStyleRaw(void) {
    return (NSInteger)EeveeTargetInterfaceStyle();
}

static void forEachView(UIView *root, void (^block)(UIView *v, BOOL *stop)) {
    if (!root || !block) return;
    NSMutableArray<UIView *> *stack = [NSMutableArray arrayWithObject:root];
    BOOL stop = NO;
    while (stack.count > 0 && !stop) {
        UIView *cur = stack.lastObject;
        [stack removeLastObject];
        block(cur, &stop);
        if (stop) break;
        NSArray<UIView *> *subs = cur.subviews;
        for (NSInteger i = (NSInteger)subs.count - 1; i >= 0; i--) {
            [stack addObject:subs[(NSUInteger)i]];
        }
    }
}

static void forEachViewExcludingOwnSubtree(UIView *root, void (^block)(UIView *v, BOOL *stop)) {
    if (!root || !block) return;
    NSMutableArray<UIView *> *stack = [NSMutableArray arrayWithObject:root];
    BOOL stop = NO;
    while (stack.count > 0 && !stop) {
        UIView *cur = stack.lastObject;
        [stack removeLastObject];
        if (isMarkedOwnView(cur) || (getClassFlags(cur.class) & EeveeClsFlagOwnView) != 0) {
            continue;
        }
        block(cur, &stop);
        if (stop) break;
        NSArray<UIView *> *subs = cur.subviews;
        if (subs.count == 0) continue;
        for (NSInteger i = (NSInteger)subs.count - 1; i >= 0; i--) {
            [stack addObject:subs[(NSUInteger)i]];
        }
    }
}

static inline void clearAssociatedObjectIfPresent(id obj, const void *key) {
    if (obj && objc_getAssociatedObject(obj, key) != nil) {
        objc_setAssociatedObject(obj, key, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
}

static BOOL extractCGColorRGBA(CGColorRef _Nullable cg, CGFloat *outR, CGFloat *outG, CGFloat *outB, CGFloat *outA) {
    if (!cg) return NO;
    initStaticCachesOnce();
    CGColorSpaceRef cs = CGColorGetColorSpace(cg);
    size_t n = CGColorGetNumberOfComponents(cg);
    const CGFloat *comps = CGColorGetComponents(cg);
    if (cs && comps) {
        CGColorSpaceModel model = CGColorSpaceGetModel(cs);
        if (model == kCGColorSpaceModelMonochrome && n >= 2) {
            if (outR) *outR = comps[0];
            if (outG) *outG = comps[0];
            if (outB) *outB = comps[0];
            if (outA) *outA = comps[1];
            return YES;
        }
        if (model == kCGColorSpaceModelRGB && n >= 4) {
            if (cs == sSRGBSpace || cs == sDeviceRGBSpace) {
                if (outR) *outR = comps[0];
                if (outG) *outG = comps[1];
                if (outB) *outB = comps[2];
                if (outA) *outA = comps[3];
                return YES;
            }
            CFStringRef csName = CGColorSpaceGetName(cs);
            if (csName && (CFEqual(csName, kCGColorSpaceSRGB) ||
                           CFEqual(csName, kCGColorSpaceExtendedSRGB) ||
                           CFEqual(csName, kCGColorSpaceGenericRGB))) {
                if (outR) *outR = comps[0];
                if (outG) *outG = comps[1];
                if (outB) *outB = comps[2];
                if (outA) *outA = comps[3];
                return YES;
            }
        }
    }
    CGColorRef conv = sSRGBSpace ? CGColorCreateCopyByMatchingToColorSpace(sSRGBSpace, kCGRenderingIntentDefault, cg, NULL) : NULL;
    CGColorRef target = conv ?: cg;
    size_t tn = CGColorGetNumberOfComponents(target);
    const CGFloat *tcomps = CGColorGetComponents(target);
    CGFloat r = 0, g = 0, b = 0, a = 0;
    BOOL ok = NO;
    if (tcomps && tn >= 4) {
        r = tcomps[0]; g = tcomps[1]; b = tcomps[2]; a = tcomps[3];
        ok = YES;
    } else if (tcomps && tn == 2) {
        r = g = b = tcomps[0]; a = tcomps[1];
        ok = YES;
    }
    if (conv) CGColorRelease(conv);
    if (ok) {
        if (outR) *outR = r;
        if (outG) *outG = g;
        if (outB) *outB = b;
        if (outA) *outA = a;
        return YES;
    }
    return NO;
}

static BOOL extractColorRGBA(UIColor * _Nullable color, CGFloat *outR, CGFloat *outG, CGFloat *outB, CGFloat *outA) {
    if (!color) return NO;
    initStaticCachesOnce();
    if (@available(iOS 13.0, *)) {
        UITraitCollection *tc = EeveeIsLightThemeActive() ? sLightTrait : sDarkTrait;
        if (tc) {
            UIColor *resolved = [color resolvedColorWithTraitCollection:tc];
            if (resolved) color = resolved;
        }
    }
    CGFloat r = 0, g = 0, b = 0, a = 0;
    if ([color getRed:&r green:&g blue:&b alpha:&a]) {
        if (outR) *outR = r;
        if (outG) *outG = g;
        if (outB) *outB = b;
        if (outA) *outA = a;
        return YES;
    }
    CGFloat w = 0;
    if ([color getWhite:&w alpha:&a]) {
        if (outR) *outR = w;
        if (outG) *outG = w;
        if (outB) *outB = w;
        if (outA) *outA = a;
        return YES;
    }
    return extractCGColorRGBA(color.CGColor, outR, outG, outB, outA);
}

static BOOL isCGColorVisible(CGColorRef _Nullable cg, CGFloat *outR, CGFloat *outG, CGFloat *outB, CGFloat *outA) {
    CGFloat r = 0, g = 0, b = 0, a = 0;
    if (!extractCGColorRGBA(cg, &r, &g, &b, &a)) return NO;
    if (a <= 0.01) return NO;
    if (outR) *outR = r;
    if (outG) *outG = g;
    if (outB) *outB = b;
    if (outA) *outA = a;
    return YES;
}

static BOOL isColorVisible(UIColor * _Nullable color, CGFloat *outR, CGFloat *outG, CGFloat *outB, CGFloat *outA) {
    CGFloat r = 0, g = 0, b = 0, a = 0;
    if (!extractColorRGBA(color, &r, &g, &b, &a)) return NO;
    if (a <= 0.01) return NO;
    if (outR) *outR = r;
    if (outG) *outG = g;
    if (outB) *outB = b;
    if (outA) *outA = a;
    return YES;
}

static BOOL isCGColorSpotifyGreen(CGColorRef _Nullable cg) {
    CGFloat r = 0, g = 0, b = 0, a = 0;
    if (!isCGColorVisible(cg, &r, &g, &b, &a)) return NO;
    return (a > 0.5 && g > 0.52 && g > r + 0.16 && g > b + 0.10);
}

static BOOL isSpotifyGreen(UIColor * _Nullable color) {
    CGFloat r = 0, g = 0, b = 0, a = 0;
    if (!isColorVisible(color, &r, &g, &b, &a)) return NO;
    return (a > 0.5 && g > 0.52 && g > r + 0.16 && g > b + 0.10);
}

static inline BOOL isBrightSpotifyAccentGreenRGBA(CGFloat r, CGFloat g, CGFloat b, CGFloat a) {
    if (a < 0.5) return NO;
    CGFloat luma = 0.299 * r + 0.587 * g + 0.114 * b;
    return (g >= 0.70 && luma >= 0.48 && g > r + 0.25 && g > b + 0.15);
}

static BOOL isBrightSpotifyAccentGreen(UIColor * _Nullable color) {
    CGFloat r = 0, g = 0, b = 0, a = 0;
    if (!isColorVisible(color, &r, &g, &b, &a)) return NO;
    return isBrightSpotifyAccentGreenRGBA(r, g, b, a);
}

static BOOL isCGColorBrightSpotifyAccentGreen(CGColorRef _Nullable cg) {
    CGFloat r = 0, g = 0, b = 0, a = 0;
    if (!isCGColorVisible(cg, &r, &g, &b, &a)) return NO;
    return isBrightSpotifyAccentGreenRGBA(r, g, b, a);
}

static inline BOOL colorPotentiallyNeedsLightTextMap(UIColor * _Nullable color) {
    if (!color) return NO;
    CGFloat r = 0, g = 0, b = 0, a = 0;
    if (!isColorVisible(color, &r, &g, &b, &a)) return NO;
    if (a < 0.22) return NO;
    CGFloat maxC = MAX(r, MAX(g, b));
    CGFloat minC = MIN(r, MIN(g, b));
    if ((maxC - minC) > 0.11) return NO;
    CGFloat luma = 0.299 * r + 0.587 * g + 0.114 * b;
    return (luma >= 0.34);
}

static BOOL colorsArrayHasSpotifyGreen(NSArray * _Nullable colors) {
    for (id obj in colors) {
        if (obj && CFGetTypeID((__bridge CFTypeRef)obj) == CGColorGetTypeID()) {
            if (isCGColorSpotifyGreen((__bridge CGColorRef)obj)) return YES;
        }
    }
    return NO;
}

#pragma mark - Context Protection

static BOOL isNowPlayingBarClassNameCStr(const char *raw) {
    if (!raw) return NO;
    return (strstr(raw, "NowPlayingBar") != NULL ||
            strstr(raw, "NowPlaying_BarImpl") != NULL ||
            strstr(raw, "MiniPlayer") != NULL);
}

static BOOL isInsideNowPlayingBar(UIView *v) {
    if (!v) return NO;
    uint64_t cached = getFrameTopoFlags(v);
    if (cached & EeveeTopoNPBKnown) {
        return (cached & EeveeTopoNPBYes) != 0;
    }
    UIView *cur = v;
    int depth = 0;
    BOOL found = NO;
    while (cur && depth++ < 42) {
        if (cur != v) {
            uint64_t ancFlags = getFrameTopoFlags(cur);
            if (ancFlags & EeveeTopoNPBKnown) {
                if (ancFlags & EeveeTopoNPBYes) {
                    found = YES;
                    break;
                }
            }
        }
        if ((getClassFlags(cur.class) & EeveeClsFlagNowPlayingBar) != 0) {
            found = YES;
            break;
        }
        if ([cur.nextResponder isKindOfClass:UIViewController.class]) {
            if ((getClassFlags(cur.nextResponder.class) & EeveeClsFlagNowPlayingBar) != 0) {
                found = YES;
                break;
            }
        }
        cur = cur.superview;
    }
    setFrameTopoFlags(v, EeveeTopoNPBKnown | (found ? EeveeTopoNPBYes : 0));
    return found;
}

static BOOL cellHasRotatedArtworkOrColoredCard(UIView *cell) {
    if (!cell) return NO;
    UIWindow *win = cell.window;
    CGFloat winW = win ? win.bounds.size.width : 400.0;
    CGSize cs = cell.bounds.size;
    // Two-column Spotify Browse / Genre category cards:
    // width is ~42..50% of screen (< 0.56), height is ~76..155pt (well above Home's 56pt shortcut tiles).
    if (cs.width < 110.0 || cs.width >= winW * 0.56 || cs.height < 72.0 || cs.height > 165.0) {
        return NO;
    }
    uint64_t cached = getFrameSurfaceFlags(cell);
    if (cached & EeveeSurfCellRotatedKnown) {
        return (cached & EeveeSurfCellRotatedYes) != 0;
    }
    __block BOOL foundRotatedThumb = NO;
    __block int checked = 0;
    forEachView(cell, ^(UIView *sub, BOOL *stop) {
        if (++checked > 36) {
            *stop = YES;
            return;
        }
        if (sub == cell || sub.hidden || sub.alpha < 0.2) return;
        if (!CGAffineTransformIsIdentity(sub.transform)) {
            CGAffineTransform t = sub.transform;
            if (fabs(t.b) > 0.08 || fabs(t.c) > 0.08) {
                foundRotatedThumb = YES;
                *stop = YES;
                return;
            }
        }
    });
    setFrameSurfaceFlags(cell, EeveeSurfCellRotatedKnown | (foundRotatedThumb ? EeveeSurfCellRotatedYes : 0));
    return foundRotatedThumb;
}

static BOOL isInsideBrowseCategoryCard(UIView *v) {
    if (!v) return NO;
    uint64_t cached = getFrameSurfaceFlags(v);
    if (cached & EeveeSurfBrowseKnown) {
        return (cached & EeveeSurfBrowseYes) != 0;
    }
    BOOL found = NO;
    UIView *cur = v;
    for (int depth = 0; cur && depth < 12; depth++) {
        if (cur != v) {
            uint64_t ancFlags = getFrameSurfaceFlags(cur);
            if ((ancFlags & EeveeSurfBrowseKnown) && (ancFlags & EeveeSurfBrowseYes)) {
                found = YES;
                break;
            }
        }
        if ([cur isKindOfClass:UICollectionView.class] ||
            [cur isKindOfClass:UITableView.class] ||
            [cur isKindOfClass:UIWindow.class]) {
            break;
        }
        NSString *aid = cur.accessibilityIdentifier;
        if (aid && ([aid containsString:@"CategoryCard"] || [aid containsString:@"GenreCard"] || [aid containsString:@"BrowseCategory"])) {
            found = YES;
            break;
        }
        if ((getClassFlags(cur.class) & EeveeClsFlagBrowseCard) != 0) {
            found = YES;
            break;
        }
        if ([cur isKindOfClass:UICollectionViewCell.class] || [cur isKindOfClass:UITableViewCell.class]) {
            if (cellHasRotatedArtworkOrColoredCard(cur)) {
                found = YES;
                break;
            }
            // Check if this cell belongs to Browse page category cards (preserve dark/colored card surface for white titles)
            UIView *listParent = cur.superview;
            if (listParent) {
                CGSize cs = cur.bounds.size;
                if (cs.height >= 48.0 && cs.height <= 180.0) {
                    UIResponder *r = listParent.nextResponder;
                    for (int k = 0; r && k < 6; k++) {
                        if ((getClassFlags(r.class) & EeveeClsFlagBrowsePage) != 0) {
                            found = YES;
                            break;
                        }
                        r = r.nextResponder;
                    }
                }
            }
            break;
        }
        cur = cur.superview;
    }
    setFrameSurfaceFlags(v, EeveeSurfBrowseKnown | (found ? EeveeSurfBrowseYes : 0));
    return found;
}

static BOOL viewContainsLabel(UIView *root) {
    if (!root) return NO;
    uint64_t cached = getFrameSurfaceFlags(root);
    if (cached & EeveeSurfHasLabelKnown) {
        return (cached & EeveeSurfHasLabelYes) != 0;
    }
    __block BOOL found = NO;
    forEachView(root, ^(UIView *sub, BOOL *stop) {
        if ([sub isKindOfClass:UILabel.class]) {
            NSString *t = ((UILabel *)sub).text;
            if (t.length > 0) {
                found = YES;
                *stop = YES;
            }
        }
    });
    setFrameSurfaceFlags(root, EeveeSurfHasLabelKnown | (found ? EeveeSurfHasLabelYes : 0));
    return found;
}

static BOOL isProtectedDarkClassNameCStr(const char *raw) {
    if (!raw) return NO;
    // Never classify UIKit internal classes (e.g. _UITextLayoutCanvasView inside search fields!) as dark Spotify Canvas/NPV views!
    if (strncmp(raw, "_UI", 3) == 0 || strncmp(raw, "UI", 2) == 0 ||
        strstr(raw, "TextLayout") != NULL || strstr(raw, "TextCanvas") != NULL) {
        return NO;
    }
    if (isNowPlayingBarClassNameCStr(raw)) {
        return NO;
    }
    // Bottom sheets, context menus, add-to-playlist, and Connect device picker adopt unified Light Liquid Glass!
    if (strstr(raw, "ContextMenu") != NULL ||
        strstr(raw, "AddToPlaylist") != NULL ||
        strstr(raw, "DevicePicker") != NULL ||
        strstr(raw, "ActionSheet") != NULL ||
        strstr(raw, "BottomSheet") != NULL) {
        return NO;
    }
    return (strstr(raw, "NowPlaying") != NULL ||
            strstr(raw, "NPV") != NULL ||
            strstr(raw, "Lyrics") != NULL ||
            strstr(raw, "Karaoke") != NULL ||
            strstr(raw, "Canvas") != NULL ||
            strstr(raw, "Fullscreen") != NULL ||
            strstr(raw, "WatchFeed") != NULL ||
            strstr(raw, "Clips") != NULL ||
            strstr(raw, "Story") != NULL ||
            strstr(raw, "VideoPlayer") != NULL ||
            strstr(raw, "PlaybackControls") != NULL ||
            strstr(raw, "PlaybackBar") != NULL ||
            strstr(raw, "PlayerViewController") != NULL ||
            strstr(raw, "CoverArtTilt") != NULL ||
            strstr(raw, "ArtworkPreview") != NULL ||
            strstr(raw, "ArtworkViewer") != NULL ||
            strstr(raw, "ExpandedArtwork") != NULL ||
            strstr(raw, "CoverArtViewer") != NULL ||
            strstr(raw, "ImageViewer") != NULL);
}

static BOOL isEeveeSwiftUISettingsClassNameCStr(const char *raw) {
    if (!raw) return NO;
    return (strstr(raw, "EeveeSettingsViewController") != NULL ||
            strstr(raw, "SponsorBlock") != NULL);
}

static BOOL isLightModalSheetVCNameCStr(const char *raw) {
    if (!raw) return NO;
    return (strstr(raw, "ContextMenu") != NULL ||
            strstr(raw, "AddToPlaylist") != NULL ||
            strstr(raw, "DevicePicker") != NULL ||
            strstr(raw, "ActionSheet") != NULL ||
            strstr(raw, "BottomSheet") != NULL ||
            strstr(raw, "Queue") != NULL ||
            strstr(raw, "Share") != NULL ||
            strstr(raw, "ActivityViewController") != NULL ||
            strstr(raw, "SleepTimer") != NULL);
}

static BOOL isProtectedDarkVCInternal(UIViewController *vc, int depth) {
    if (!vc || depth > 8) return NO;
    UIViewController *cur = vc;
    int guard = 0;
    while (cur && guard++ < 16) {
        uint64_t cf = getClassFlags(cur.class);
        if (cf & EeveeClsFlagLightModalSheetVC) return NO;
        if (cf & EeveeClsFlagProtectedDark) return YES;
        cur = cur.parentViewController;
    }
    // Full-screen / custom-transition modals presented directly from full-screen Now Playing
    // (e.g. expanded album artwork zoom viewer) stay dark alongside the player so white status bars stay legible.
    UIViewController *presenter = vc.presentingViewController;
    if (presenter &&
        (vc.modalPresentationStyle == UIModalPresentationFullScreen ||
         vc.modalPresentationStyle == UIModalPresentationOverFullScreen ||
         vc.modalPresentationStyle == UIModalPresentationCustom)) {
        if (vc.isViewLoaded && vc.view && isInsideSheetContainer(vc.view)) {
            return NO;
        }
        if (isProtectedDarkVCInternal(presenter, depth + 1)) {
            return YES;
        }
        // Check if the presenter is hosting a full-screen Now Playing child VC on top.
        for (UIViewController *child in presenter.childViewControllers) {
            if (child != vc && child.isViewLoaded && child.view.window && !child.view.hidden && child.view.alpha > 0.5) {
                CGSize cs = child.view.bounds.size;
                if (cs.height >= 450.0 && (getClassFlags(child.class) & EeveeClsFlagProtectedDark) != 0) {
                    return YES;
                }
            }
        }
    }
    return NO;
}

static BOOL isProtectedDarkVC(UIViewController *vc) {
    return isProtectedDarkVCInternal(vc, 0);
}

static BOOL isNativeAdaptiveSettingsVC(UIViewController *vc) {
    UIViewController *cur = vc;
    int guard = 0;
    while (cur && guard++ < 12) {
        if (getClassFlags(cur.class) & EeveeClsFlagEeveeSettings) return YES;
        cur = cur.parentViewController;
    }
    return NO;
}

static UIView * _Nullable enclosingStockTabBar(UIView *v) {
    UIView *cur = v;
    int depth = 0;
    while (cur && depth++ < 14) {
        if (getClassFlags(cur.class) & EeveeClsFlagStockTabBar) {
            return cur;
        }
        cur = cur.superview;
    }
    return nil;
}

static BOOL stockTabBarHasGlassOverlay(UIView *stockBar) {
    if (!stockBar) return NO;
    if (atomic_load_explicit(&gLiquidGlassTabBarActive, memory_order_relaxed)) {
        return YES;
    }
    for (UIView *sub in stockBar.subviews) {
        if (getClassFlags(sub.class) & EeveeClsFlagOwnView) {
            const char *scn = class_getName(sub.class);
            if (scn && strstr(scn, "GlassSystemTabBar") != NULL) {
                return YES;
            }
        }
    }
    return NO;
}

static BOOL isInsideHiddenStockTabBar(UIView *v) {
    if (!v) return NO;
    uint64_t cached = getFrameTopoFlags(v);
    if (cached & EeveeTopoHidTabKnown) {
        return (cached & EeveeTopoHidTabYes) != 0;
    }
    // Fast path: if Liquid Glass TabBar is active and parent already resolved VisTab/HidTab
    UIView *stockBar = enclosingStockTabBar(v);
    BOOL res = (stockBar != nil && stockTabBarHasGlassOverlay(stockBar));
    setFrameTopoFlags(v, EeveeTopoHidTabKnown | (res ? EeveeTopoHidTabYes : 0));
    return res;
}

static BOOL isInsideVisibleStockTabBar(UIView *v) {
    if (!v) return NO;
    uint64_t cached = getFrameTopoFlags(v);
    if (cached & EeveeTopoVisTabKnown) {
        return (cached & EeveeTopoVisTabYes) != 0;
    }
    UIView *stockBar = enclosingStockTabBar(v);
    BOOL res = (stockBar != nil && !stockTabBarHasGlassOverlay(stockBar));
    setFrameTopoFlags(v, EeveeTopoVisTabKnown | (res ? EeveeTopoVisTabYes : 0));
    return res;
}

static BOOL isInsideGlassNowPlayingBar(UIView *v) {
    if (!v) return NO;
    uint64_t cached = getFrameSurfaceFlags(v);
    if (cached & EeveeSurfGlassNPBKnown) {
        return (cached & EeveeSurfGlassNPBYes) != 0;
    }
    if (atomic_load_explicit(&gLiquidGlassNowPlayingBarActive, memory_order_relaxed) &&
        isInsideNowPlayingBar(v)) {
        setFrameSurfaceFlags(v, EeveeSurfGlassNPBKnown | EeveeSurfGlassNPBYes);
        return YES;
    }
    BOOL res = NO;
    UIView *cur = v;
    int depth = 0;
    while (cur && depth++ < 42) {
        if (isLayerInterceptedBG(cur.layer)) {
            res = YES;
            break;
        }
        if (getClassFlags(cur.class) & EeveeClsFlagNowPlayingBar) {
            for (UIView *sub in cur.subviews) {
                if (isMarkedOwnView(sub) && [sub isKindOfClass:UIVisualEffectView.class]) {
                    res = YES;
                    break;
                }
            }
            if (!res && cur.superview) {
                for (UIView *sib in cur.superview.subviews) {
                    if (isMarkedOwnView(sib) && [sib isKindOfClass:UIVisualEffectView.class]) {
                        res = YES;
                        break;
                    }
                }
            }
            break;
        }
        cur = cur.superview;
    }
    setFrameSurfaceFlags(v, EeveeSurfGlassNPBKnown | (res ? EeveeSurfGlassNPBYes : 0));
    return res;
}

static BOOL cgColorIsDarkRenderedSurface(CGColorRef _Nullable cg) {
    CGFloat r = 0, g = 0, b = 0, a = 0;
    if (!isCGColorVisible(cg, &r, &g, &b, &a)) return NO;
    if (a < 0.45) return NO;
    CGFloat luma = 0.299 * r + 0.587 * g + 0.114 * b;
    return luma < 0.55;
}

static BOOL colorIsDarkRenderedSurface(UIColor * _Nullable color) {
    CGFloat r = 0, g = 0, b = 0, a = 0;
    if (!isColorVisible(color, &r, &g, &b, &a)) return NO;
    if (a < 0.45) return NO;
    CGFloat luma = 0.299 * r + 0.587 * g + 0.114 * b;
    return luma < 0.55;
}

static BOOL viewHasDarkRenderedCardBg(UIView *u) {
    if (!u || u.hidden || u.alpha < 0.2 || isLayerInterceptedBG(u.layer)) return NO;
    if (colorIsDarkRenderedSurface(u.backgroundColor)) return YES;
    if (u.layer.backgroundColor && cgColorIsDarkRenderedSurface(u.layer.backgroundColor)) return YES;
    for (CALayer *sl in u.layer.sublayers) {
        if (sl.hidden || sl.opacity < 0.2 || [sl.delegate isKindOfClass:UIView.class] || isLayerInterceptedBG(sl)) continue;
        CGSize ssz = sl.bounds.size;
        if (ssz.width < 120.0 || ssz.height < 32.0) continue;
        if (sl.backgroundColor && cgColorIsDarkRenderedSurface(sl.backgroundColor)) return YES;
        if ([sl isKindOfClass:CAShapeLayer.class]) {
            CGColorRef fc = ((CAShapeLayer *)sl).fillColor;
            if (fc && cgColorIsDarkRenderedSurface(fc)) return YES;
        }
    }
    return NO;
}

static BOOL isStockNowPlayingBarOnDarkSurface(UIView *v) {
    UIView *cur = v;
    for (int depth = 0; cur && depth < 28; depth++) {
        if ([cur isKindOfClass:UIWindow.class]) break;
        if (depth > 0 && cur.bounds.size.width >= 150.0 && cur.bounds.size.height >= 36.0 && cur.bounds.size.height <= 120.0) {
            if (viewHasHighSatBg(cur) || viewHasDarkRenderedCardBg(cur)) {
                return YES;
            }
            for (UIView *sib in cur.subviews) {
                if (sib == v || isInsideOwnView(sib) || sib.hidden || sib.alpha < 0.2) continue;
                if (sib.bounds.size.width >= cur.bounds.size.width * 0.70 && sib.bounds.size.height >= 36.0) {
                    if (viewHasHighSatBg(sib) || viewHasDarkRenderedCardBg(sib)) {
                        return YES;
                    }
                }
            }
        }
        if ((getClassFlags(cur.class) & EeveeClsFlagNowPlayingBar) && cur.bounds.size.height >= 44.0) {
            if (viewHasHighSatBg(cur) || viewHasDarkRenderedCardBg(cur)) return YES;
        }
        cur = cur.superview;
    }
    return NO;
}

static BOOL isInSkippedContext(UIView *v, BOOL *outIsProtectedDark) {
    if (outIsProtectedDark) *outIsProtectedDark = NO;
    if (!v) return YES;

    uint64_t cached = getFrameTopoFlags(v);
    if (cached & EeveeTopoSkipKnown) {
        BOOL skip = (cached & EeveeTopoSkipYes) != 0;
        if (outIsProtectedDark) *outIsProtectedDark = (cached & EeveeTopoSkipProtDark) != 0;
        return skip;
    }

    if (isInsideHiddenStockTabBar(v)) {
        setFrameTopoFlags(v, EeveeTopoSkipKnown | EeveeTopoSkipYes);
        return YES;
    }
    // Check mini player FIRST so child views whose class contains "NowPlaying" (e.g. track title/marquee labels)
    // are never prematurely blocked as full-screen player views before reaching the enclosing NowPlayingBar!
    if (isInsideNowPlayingBar(v)) {
        setFrameTopoFlags(v, EeveeTopoSkipKnown);
        return NO;
    }

    BOOL skipped = NO;
    BOOL protDark = NO;
    UIView *cur = v;
    int depth = 0;
    while (cur && depth++ < 42) {
        if (cur != v) {
            uint64_t ancFlags = getFrameTopoFlags(cur);
            if (ancFlags & EeveeTopoSkipKnown) {
                skipped = (ancFlags & EeveeTopoSkipYes) != 0;
                protDark = (ancFlags & EeveeTopoSkipProtDark) != 0;
                break;
            }
        }
        uint64_t cf = getClassFlags(cur.class);
        if (cf & EeveeClsFlagEeveeSettings) {
            skipped = YES;
            protDark = NO;
            break; // Native SwiftUI adapts via overrideUserInterfaceStyle
        }
        if (cf & EeveeClsFlagProtectedDark) {
            skipped = YES;
            protDark = YES;
            break;
        }
        if (cf & EeveeClsFlagInvertPageHost) {
            // Pure SwiftUI hardcoded-dark page (Profile playlists visibility): the whole subtree is adapted by one
            // hue-preserving invert filter on the hosting view, so per-view/per-layer color remapping must stay off.
            skipped = YES;
            protDark = NO;
            break;
        }
        if ([cur.nextResponder isKindOfClass:UIViewController.class]) {
            UIViewController *vc = (UIViewController *)cur.nextResponder;
            if (isNativeAdaptiveSettingsVC(vc)) {
                skipped = YES;
                protDark = NO;
                break;
            }
            if (isProtectedDarkVC(vc)) {
                skipped = YES;
                protDark = YES;
                break;
            }
        }
        cur = cur.superview;
    }
    setFrameTopoFlags(v, EeveeTopoSkipKnown | (skipped ? EeveeTopoSkipYes : 0) | (protDark ? EeveeTopoSkipProtDark : 0));
    if (outIsProtectedDark) *outIsProtectedDark = protDark;
    return skipped;
}

static BOOL isHighSaturationColor(UIColor * _Nullable color) {
    CGFloat r = 0, g = 0, b = 0, a = 0;
    if (!isColorVisible(color, &r, &g, &b, &a)) return NO;
    if (a < 0.35) return NO;
    CGFloat maxC = MAX(r, MAX(g, b));
    CGFloat minC = MIN(r, MIN(g, b));
    return (maxC - minC) > 0.14;
}

static BOOL isCGColorTintedSurfaceRGBA(CGFloat r, CGFloat g, CGFloat b, CGFloat a) {
    if (a < 0.35) return NO;
    CGFloat maxC = MAX(r, MAX(g, b));
    CGFloat minC = MIN(r, MIN(g, b));
    CGFloat luma = 0.299 * r + 0.587 * g + 0.114 * b;
    return ((maxC - minC) > 0.085 && luma < 0.74);
}

static BOOL isCGColorTintedSurface(CGColorRef _Nullable cg) {
    CGFloat r = 0, g = 0, b = 0, a = 0;
    if (!isCGColorVisible(cg, &r, &g, &b, &a)) return NO;
    return isCGColorTintedSurfaceRGBA(r, g, b, a);
}

// Closes the 0.09..0.14 chroma gap against mapDarkBgToLightSized while excluding pastel light washes (luma >= 0.74).
static BOOL isTintedSurfaceColor(UIColor * _Nullable color) {
    CGFloat r = 0, g = 0, b = 0, a = 0;
    if (!isColorVisible(color, &r, &g, &b, &a)) return NO;
    return isCGColorTintedSurfaceRGBA(r, g, b, a);
}

// Detects dark background colors that Light Mode intentionally keeps dark (e.g. translucent dark pills like
// "Preview playlist" rgba(0,0,0,0.45), tinted dark card fills, or mid-dark fills with 0.32 < luma < 0.46)
// without matching standard neutral dark surfaces that mapDarkBgToLightSized converts to white/light-gray.
static BOOL isPreservedDarkRGBA(CGFloat r, CGFloat g, CGFloat b, CGFloat a, UIView * _Nullable view, CGSize sz) {
    if (a < 0.28) return NO;
    CGFloat luma = 0.299 * r + 0.587 * g + 0.114 * b;
    if (luma >= 0.46) return NO;
    if (isCGColorTintedSurfaceRGBA(r, g, b, a)) return YES;
    if (a < 0.55) {
        if (luma >= 0.38) return NO;
    } else {
        if (luma <= 0.32) return NO;
    }
    if (view && isSheetBackdropCanvas(view, sz)) return NO;
    if (view && looksLikeStandaloneLightPageChip(view, sz)) return NO;
    if (a < 0.55 && view) {
        UIWindow *win = view.window;
        CGFloat winH = win ? win.bounds.size.height : 844.0;
        CGFloat h = (sz.height > 0.0) ? sz.height : view.bounds.size.height;
        if (h >= winH * 0.55) return NO;
    }
    return YES;
}

static BOOL isPreservedDarkSurfaceColor(UIColor * _Nullable color, UIView * _Nullable view, CGSize sz) {
    CGFloat r = 0, g = 0, b = 0, a = 0;
    if (!isColorVisible(color, &r, &g, &b, &a)) return NO;
    return isPreservedDarkRGBA(r, g, b, a, view, sz);
}

static BOOL isCGColorPreservedDarkSurface(CGColorRef _Nullable cg, UIView * _Nullable view, CGSize sz) {
    CGFloat r = 0, g = 0, b = 0, a = 0;
    if (!isCGColorVisible(cg, &r, &g, &b, &a)) return NO;
    return isPreservedDarkRGBA(r, g, b, a, view, sz);
}

// Detects transparent-to-neutral-dark fade scrims (e.g. Profile empty playlist skeleton fade-out clear -> #121212)
// which must ALWAYS remap to clear -> white in Light Mode and never be treated as dark promo cards!
static BOOL isNeutralDarkFadeScrimGradient(NSArray * _Nullable colors) {
    if (colors.count < 2) return NO;
    BOOL hasTransparentStop = NO;
    BOOL hasVisibleDarkStop = NO;
    for (id obj in colors) {
        if (!obj || CFGetTypeID((__bridge CFTypeRef)obj) != CGColorGetTypeID()) continue;
        CGFloat r = 0, g = 0, b = 0, a = 0;
        if (!extractCGColorRGBA((__bridge CGColorRef)obj, &r, &g, &b, &a)) continue;
        CGFloat maxC = MAX(r, MAX(g, b));
        CGFloat minC = MIN(r, MIN(g, b));
        CGFloat luma = 0.299 * r + 0.587 * g + 0.114 * b;
        if (a <= 0.15) {
            hasTransparentStop = YES;
            if (a > 0.01 && ((maxC - minC) > 0.12 || luma > 0.35)) {
                return NO;
            }
        } else {
            if ((maxC - minC) > 0.08 || luma > 0.32) {
                return NO;
            }
            hasVisibleDarkStop = YES;
        }
    }
    return (hasTransparentStop && hasVisibleDarkStop);
}

static BOOL gradientLayerHasDarkOrTintedSurface(CAGradientLayer * _Nullable gl) {
    if (!gl || gl.hidden || gl.opacity < 0.2 || isLayerInterceptedBG(gl)) return NO;
    // Already remapped to a light pastel/white gradient by our theme engine
    if (objc_getAssociatedObject(gl, &kOrigGradColorsKey) != nil) return NO;
    NSArray *colors = gl.colors;
    if (colors.count == 0) return NO;
    if (isNeutralDarkFadeScrimGradient(colors)) return NO;
    for (id obj in colors) {
        if (!obj || CFGetTypeID((__bridge CFTypeRef)obj) != CGColorGetTypeID()) continue;
        CGFloat r = 0, g = 0, b = 0, a = 0;
        if (!isCGColorVisible((__bridge CGColorRef)obj, &r, &g, &b, &a)) continue;
        if (a < 0.30) continue;
        CGFloat luma = 0.299 * r + 0.587 * g + 0.114 * b;
        if (isCGColorTintedSurfaceRGBA(r, g, b, a) || luma < 0.45) {
            return YES;
        }
    }
    return NO;
}

static BOOL viewHasHighSatBg(UIView *u) {
    if (!u || u.hidden || u.alpha < 0.2) return NO;
    // If our Liquid Glass background interceptor cleared this layer (e.g. Mini Player card),
    // the visual surface underneath is translucent light glass, NOT the intercepted album color!
    if (isLayerInterceptedBG(u.layer)) return NO;
    uint64_t cached = getFrameSurfaceFlags(u);
    if (cached & EeveeSurfHighSatKnown) {
        return (cached & EeveeSurfHighSatYes) != 0;
    }
    BOOL res = NO;
    UIColor *liveBg = u.backgroundColor;
    UIColor *origBg = objc_getAssociatedObject(u, &kOrigBgColorKey);
    UIColor *checkBg = (liveBg && (isSpotifyGreen(liveBg) || isTintedSurfaceColor(liveBg))) ? liveBg : (origBg ?: liveBg);
    if (isTintedSurfaceColor(checkBg) && !isBrightSpotifyAccentGreen(checkBg)) {
        res = YES;
    } else if (u.layer.backgroundColor && isCGColorTintedSurface(u.layer.backgroundColor) &&
               !isCGColorBrightSpotifyAccentGreen(u.layer.backgroundColor)) {
        res = YES;
    } else if ([u.layer isKindOfClass:CAGradientLayer.class] &&
               gradientLayerHasDarkOrTintedSurface((CAGradientLayer *)u.layer)) {
        res = YES;
    } else if ([u.layer isKindOfClass:CAShapeLayer.class]) {
        CAShapeLayer *sh = (CAShapeLayer *)u.layer;
        UIColor *origFill = objc_getAssociatedObject(sh, &kOrigShapeFillKey);
        BOOL liveAccent = (sh.fillColor && (isCGColorSpotifyGreen(sh.fillColor) || isCGColorTintedSurface(sh.fillColor)));
        if (liveAccent) {
            if (isCGColorTintedSurface(sh.fillColor) && !isCGColorBrightSpotifyAccentGreen(sh.fillColor)) {
                res = YES;
            }
        } else if (origFill ? (isTintedSurfaceColor(origFill) && !isBrightSpotifyAccentGreen(origFill))
                            : (sh.fillColor && isCGColorTintedSurface(sh.fillColor) && !isCGColorBrightSpotifyAccentGreen(sh.fillColor))) {
            res = YES;
        }
    }
    if (!res) {
        for (CALayer *sl in u.layer.sublayers) {
            if (sl.hidden || sl.opacity < 0.2 || [sl.delegate isKindOfClass:UIView.class] || isLayerInterceptedBG(sl)) continue;
            BOOL fillsHost = (sl.bounds.size.width >= u.bounds.size.width * 0.75 &&
                              sl.bounds.size.height >= u.bounds.size.height * 0.70);
            if (!fillsHost) continue;
            if ([sl isKindOfClass:CAShapeLayer.class]) {
                CAShapeLayer *sh = (CAShapeLayer *)sl;
                UIColor *origFill = objc_getAssociatedObject(sh, &kOrigShapeFillKey);
                BOOL liveAccent = (sh.fillColor && (isCGColorSpotifyGreen(sh.fillColor) || isCGColorTintedSurface(sh.fillColor)));
                if (liveAccent) {
                    if (isCGColorTintedSurface(sh.fillColor) && !isCGColorBrightSpotifyAccentGreen(sh.fillColor)) {
                        res = YES; break;
                    }
                } else if (origFill ? (isTintedSurfaceColor(origFill) && !isBrightSpotifyAccentGreen(origFill))
                                    : (sh.fillColor && isCGColorTintedSurface(sh.fillColor) && !isCGColorBrightSpotifyAccentGreen(sh.fillColor))) {
                    res = YES; break;
                }
            } else if ([sl isKindOfClass:CAGradientLayer.class]) {
                if (gradientLayerHasDarkOrTintedSurface((CAGradientLayer *)sl)) {
                    res = YES; break;
                }
            } else if (sl.backgroundColor && isCGColorTintedSurface(sl.backgroundColor) &&
                       !isCGColorBrightSpotifyAccentGreen(sl.backgroundColor)) {
                res = YES; break;
            }
        }
    }
    setFrameSurfaceFlags(u, EeveeSurfHighSatKnown | (res ? EeveeSurfHighSatYes : 0));
    return res;
}

static BOOL viewHasPreservedDarkBg(UIView *u) {
    if (!u || u.hidden || u.alpha < 0.2 || isLayerInterceptedBG(u.layer)) return NO;
    uint64_t cached = getFrameSurfaceFlags(u);
    if (cached & EeveeSurfPreservedDarkKnown) {
        return (cached & EeveeSurfPreservedDarkYes) != 0;
    }
    BOOL res = NO;
    CGSize sz = u.bounds.size;
    if (isPreservedDarkSurfaceColor(u.backgroundColor, u, sz)) {
        res = YES;
    } else if (u.layer.backgroundColor && isCGColorPreservedDarkSurface(u.layer.backgroundColor, u, sz)) {
        res = YES;
    } else if ([u.layer isKindOfClass:CAShapeLayer.class]) {
        CAShapeLayer *sh = (CAShapeLayer *)u.layer;
        if (sh.fillColor && isCGColorPreservedDarkSurface(sh.fillColor, u, sh.bounds.size)) {
            res = YES;
        }
    }
    if (!res) {
        for (CALayer *sl in u.layer.sublayers) {
            if (sl.hidden || sl.opacity < 0.2 || [sl.delegate isKindOfClass:UIView.class] || isLayerInterceptedBG(sl)) continue;
            BOOL fillsHost = (sz.width > 1.0 && sz.height > 1.0 &&
                              sl.bounds.size.width >= sz.width * 0.75 &&
                              sl.bounds.size.height >= sz.height * 0.70);
            if (!fillsHost) continue;
            if ([sl isKindOfClass:CAShapeLayer.class]) {
                CAShapeLayer *sh = (CAShapeLayer *)sl;
                if (sh.fillColor && isCGColorPreservedDarkSurface(sh.fillColor, u, sl.bounds.size)) {
                    res = YES; break;
                }
            } else if (sl.backgroundColor && isCGColorPreservedDarkSurface(sl.backgroundColor, u, sl.bounds.size)) {
                res = YES; break;
            }
        }
    }
    setFrameSurfaceFlags(u, EeveeSurfPreservedDarkKnown | (res ? EeveeSurfPreservedDarkYes : 0));
    return res;
}

static BOOL evaluate4x4RGBAIsDarkOrTinted(const uint8_t pixels[4 * 4 * 4]) {
    int opaque = 0;
    double sumLuma = 0.0;
    double sumSpread = 0.0;
    for (int i = 0; i < 16; i++) {
        uint8_t a = pixels[i * 4 + 3];
        if (a < 72) continue;
        opaque++;
        double af = (double)a / 255.0;
        double r = MIN(1.0, ((double)pixels[i * 4 + 0] / 255.0) / af);
        double g = MIN(1.0, ((double)pixels[i * 4 + 1] / 255.0) / af);
        double b = MIN(1.0, ((double)pixels[i * 4 + 2] / 255.0) / af);
        double luma = 0.299 * r + 0.587 * g + 0.114 * b;
        double spread = MAX(r, MAX(g, b)) - MIN(r, MIN(g, b));
        sumLuma += luma;
        sumSpread += spread;
    }
    if (opaque < 10) return NO;
    double avgLuma = sumLuma / (double)opaque;
    double avgSpread = sumSpread / (double)opaque;
    return (avgLuma < 0.50 || (avgLuma < 0.70 && avgSpread > 0.085));
}

static BOOL cgImageLooksDarkOrTintedSurface(CGImageRef _Nullable cgImg) {
    if (!cgImg) return NO;
    initStaticCachesOnce();
    if (!sDeviceRGBSpace) return NO;
    uint8_t pixels[4 * 4 * 4];
    memset(pixels, 0, sizeof(pixels));
    CGContextRef ctx = CGBitmapContextCreate(pixels, 4, 4, 8, 4 * 4, sDeviceRGBSpace,
                                             kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
    if (!ctx) return NO;
    CGContextSetInterpolationQuality(ctx, kCGInterpolationLow);
    CGContextDrawImage(ctx, CGRectMake(0, 0, 4, 4), cgImg);
    CGContextRelease(ctx);
    return evaluate4x4RGBAIsDarkOrTinted(pixels);
}

static BOOL uiImageLooksDarkOrTintedSurface(UIImage * _Nullable img) {
    if (!img) return NO;
    CGImageRef cg = img.CGImage;
    if (!cg) return YES;
    NSNumber *cached = objc_getAssociatedObject(img, &kIsDarkSurfaceImageCacheKey);
    if (cached) return cached.boolValue;
    BOOL result = cgImageLooksDarkOrTintedSurface(cg);
    objc_setAssociatedObject(img, &kIsDarkSurfaceImageCacheKey, @(result), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return result;
}

static BOOL isExcludedFromCardBackingSample(UIView *u) {
    if (!u || u.hidden || u.alpha < 0.2 || isInsideOwnView(u) || isLayerInterceptedBG(u.layer)) return YES;
    if ([u isKindOfClass:UIVisualEffectView.class] ||
        [u isKindOfClass:UILabel.class] ||
        [u isKindOfClass:UIButton.class] ||
        [u isKindOfClass:UITextField.class] ||
        [u isKindOfClass:UITextView.class] ||
        [u isKindOfClass:UIScrollView.class] ||
        [u isKindOfClass:UITableView.class] ||
        [u isKindOfClass:UICollectionView.class]) {
        return YES;
    }
    if (getClassFlags(u.layer.class) & EeveeClsFlagMetalOrVideoLayer) {
        return YES;
    }
    return NO;
}

static BOOL sampleRenderedLayerContentsIsDarkOrTinted(UIView *u, BOOL allowSubtreeRender) {
    static BOOL sSamplingLayer = NO;
    if (sSamplingLayer || !NSThread.isMainThread || isExcludedFromCardBackingSample(u)) return NO;

    CGSize sz = u.bounds.size;
    if (sz.width < 180.0 || sz.height < 96.0) return NO;

    id contents = u.layer.contents;
    if (!contents && !allowSubtreeRender) return NO;

    uint64_t gen = currentThemeGeneration();
    uintptr_t contentsPtr = (uintptr_t)(__bridge void *)contents;
    int rw = (int)llround(sz.width);
    int rh = (int)llround(sz.height);
    CFTimeInterval now = CACurrentMediaTime();

    NSDictionary *cache = objc_getAssociatedObject(u, &kSampledCardBgCacheKey);
    if (cache &&
        [cache[@"g"] unsignedLongLongValue] == gen &&
        [cache[@"c"] unsignedLongLongValue] == (unsigned long long)contentsPtr &&
        [cache[@"w"] intValue] == rw &&
        [cache[@"h"] intValue] == rh &&
        [cache[@"s"] boolValue] == allowSubtreeRender &&
        (contents != nil || (now - [cache[@"t"] doubleValue]) < 1.20)) {
        return [cache[@"r"] boolValue];
    }

    initStaticCachesOnce();
    BOOL result = NO;
    sSamplingLayer = YES;
    @try {
        if (contents && CFGetTypeID((__bridge CFTypeRef)contents) == CGImageGetTypeID()) {
            result = cgImageLooksDarkOrTintedSurface((__bridge CGImageRef)contents);
        } else if (contents) {
            // Render ONLY this layer's own backing store (CABackingStore from drawRect:/SwiftUI) via an isolated
            // childless probe layer so child artwork/labels are never mixed in and drawRect: is never re-entered!
            uint8_t pixels[4 * 4 * 4];
            memset(pixels, 0, sizeof(pixels));
            if (sDeviceRGBSpace) {
                CGContextRef ctx = CGBitmapContextCreate(pixels, 4, 4, 8, 4 * 4, sDeviceRGBSpace,
                                                         kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
                if (ctx) {
                    CALayer *probe = [CALayer layer];
                    probe.bounds = CGRectMake(0, 0, 4, 4);
                    probe.contents = contents;
                    probe.contentsGravity = kCAGravityResize;
                    probe.opacity = u.layer.opacity;
                    [probe renderInContext:ctx];
                    CGContextRelease(ctx);
                    result = evaluate4x4RGBAIsDarkOrTinted(pixels);
                }
            }
        } else if (allowSubtreeRender && u.subviews.count <= 4 && !viewContainsLabel(u)) {
            // Pure background-only container (no labels, tiny subview count, e.g. SwiftUI LinearGradient host)
            uint8_t pixels[4 * 4 * 4];
            memset(pixels, 0, sizeof(pixels));
            if (sDeviceRGBSpace) {
                CGContextRef ctx = CGBitmapContextCreate(pixels, 4, 4, 8, 4 * 4, sDeviceRGBSpace,
                                                         kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
                if (ctx) {
                    CGContextScaleCTM(ctx, 4.0 / sz.width, 4.0 / sz.height);
                    [u.layer renderInContext:ctx];
                    CGContextRelease(ctx);
                    result = evaluate4x4RGBAIsDarkOrTinted(pixels);
                }
            }
        }
    } @catch (NSException *ex) {
        (void)ex;
    } @finally {
        sSamplingLayer = NO;
    }

    objc_setAssociatedObject(u, &kSampledCardBgCacheKey, @{
        @"g": @(gen),
        @"c": @((unsigned long long)contentsPtr),
        @"w": @(rw),
        @"h": @(rh),
        @"s": @(allowSubtreeRender),
        @"t": @(now),
        @"r": @(result),
    }, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return result;
}

static BOOL subtreeHasFullBleedPhoto(UIView *container, CGSize cardSize, int depth) {
    if (!container || container.hidden || container.alpha < 0.2 || depth > 4) return NO;
    if (depth == 0) {
        uint64_t cached = getFrameSurfaceFlags(container);
        if (cached & EeveeSurfSubtreePhotoKnown) {
            return (cached & EeveeSurfSubtreePhotoYes) != 0;
        }
    }
    CGSize cs = container.bounds.size;
    BOOL found = NO;
    if ([container isKindOfClass:UIImageView.class]) {
        UIImageView *iv = (UIImageView *)container;
        if (iv.image && cs.width >= cardSize.width * 0.80 && cs.height >= cardSize.height * 0.72 &&
            cs.width >= 200.0 && cs.height >= 110.0) {
            found = YES;
        }
    }
    if (!found && (getClassFlags(container.layer.class) & EeveeClsFlagAVPlayerLayer) &&
        cs.width >= cardSize.width * 0.80 && cs.height >= cardSize.height * 0.72 &&
        cs.width >= 200.0 && cs.height >= 110.0) {
        found = YES;
    }
    if (!found && cs.width >= cardSize.width * 0.75 && cs.height >= cardSize.height * 0.70) {
        for (UIView *sub in container.subviews) {
            if (subtreeHasFullBleedPhoto(sub, cardSize, depth + 1)) {
                found = YES;
                break;
            }
        }
    }
    if (depth == 0) {
        setFrameSurfaceFlags(container, EeveeSurfSubtreePhotoKnown | (found ? EeveeSurfSubtreePhotoYes : 0));
    }
    return found;
}

static BOOL subtreeHasDarkOrColoredCardBg(UIView *container, CGSize cardSize, int depth) {
    if (!container || container.hidden || container.alpha < 0.2 || isInsideOwnView(container) || depth > 3) return NO;
    if (depth == 0) {
        uint64_t cached = getFrameSurfaceFlags(container);
        if (cached & EeveeSurfSubtreeDarkKnown) {
            return (cached & EeveeSurfSubtreeDarkYes) != 0;
        }
    }
    CGSize cs = container.bounds.size;
    BOOL found = NO;
    if (cs.width >= cardSize.width * 0.75 && cs.height >= cardSize.height * 0.70) {
        if (viewHasHighSatBg(container) || viewHasPreservedDarkBg(container)) {
            found = YES;
        } else if ([container isKindOfClass:UIImageView.class]) {
            UIImageView *iv = (UIImageView *)container;
            if (iv.image && cs.width >= 180.0 && cs.height >= 96.0 &&
                uiImageLooksDarkOrTintedSurface(iv.image)) {
                found = YES;
            }
        }
        if (!found && sampleRenderedLayerContentsIsDarkOrTinted(container, (depth == 0))) {
            found = YES;
        }
        if (!found) {
            for (UIView *sub in container.subviews) {
                if (subtreeHasDarkOrColoredCardBg(sub, cardSize, depth + 1)) {
                    found = YES;
                    break;
                }
            }
        }
    }
    if (depth == 0) {
        setFrameSurfaceFlags(container, EeveeSurfSubtreeDarkKnown | (found ? EeveeSurfSubtreeDarkYes : 0));
    }
    return found;
}

static BOOL isOverFullBleedMediaCard(UIView *v) {
    if (!v) return NO;
    uint64_t cached = getFrameSurfaceFlags(v);
    if (cached & EeveeSurfMediaKnown) {
        return (cached & EeveeSurfMediaYes) != 0;
    }
    if (isInsideNowPlayingBar(v) || isInsideVisibleStockTabBar(v) || isInsideSheetContainer(v)) {
        setFrameSurfaceFlags(v, EeveeSurfMediaKnown);
        return NO;
    }
    UIWindow *win = v.window;
    CGFloat winH = win ? win.bounds.size.height : 844.0;
    UIView *branch = v;
    UIView *cur = v.superview;
    BOOL found = NO;
    for (int depth = 1; cur && depth <= 14; depth++) {
        if ([cur isKindOfClass:UIScrollView.class] ||
            [cur isKindOfClass:UITableView.class] ||
            [cur isKindOfClass:UICollectionView.class] ||
            [cur isKindOfClass:UIWindow.class]) {
            break;
        }
        CGSize cs = cur.bounds.size;
        if (cs.width >= 200.0 && cs.height >= 110.0 && cs.height < winH * 0.52) {
            NSArray<UIView *> *subs = cur.subviews;
            NSUInteger branchIdx = [subs indexOfObjectIdenticalTo:branch];
            if (branchIdx != NSNotFound && branchIdx > 0) {
                CGRect vInCur = [cur convertRect:v.bounds fromView:v];
                CGFloat vArea = vInCur.size.width * vInCur.size.height;
                if (vArea > 1.0) {
                    for (NSUInteger i = 0; i < branchIdx; i++) {
                        UIView *sib = subs[i];
                        if (isInsideOwnView(sib) || sib.hidden || sib.alpha < 0.2) continue;
                        if (subtreeHasFullBleedPhoto(sib, cs, 0)) {
                            CGRect inter = CGRectIntersection(vInCur, sib.frame);
                            if (!CGRectIsNull(inter) && (inter.size.width * inter.size.height) >= vArea * 0.50) {
                                found = YES;
                                break;
                            }
                        }
                    }
                    if (found) break;
                }
            }
        }
        if ([cur isKindOfClass:UICollectionViewCell.class] || [cur isKindOfClass:UITableViewCell.class]) {
            break;
        }
        branch = cur;
        cur = cur.superview;
    }
    setFrameSurfaceFlags(v, EeveeSurfMediaKnown | (found ? EeveeSurfMediaYes : 0));
    return found;
}

// Detects full-width or inset dark/tinted recommendation/promo cards (e.g. Home "Made For You" showcase cards
// rendered via tinted/dark fills, gradients, background sibling views, or custom drawRect:/SwiftUI layers).
static BOOL isInsideDarkOrColoredPromoCard(UIView *v) {
    if (!v) return NO;
    uint64_t cached = getFrameSurfaceFlags(v);
    if (cached & EeveeSurfPromoKnown) {
        return (cached & EeveeSurfPromoYes) != 0;
    }
    if (isInsideNowPlayingBar(v) || isInsideVisibleStockTabBar(v) || isInsideSheetContainer(v)) {
        setFrameSurfaceFlags(v, EeveeSurfPromoKnown);
        return NO;
    }
    UIWindow *win = v.window;
    CGFloat winH = win ? win.bounds.size.height : 844.0;
    UIView *branch = v;
    UIView *cur = v.superview;
    BOOL found = NO;
    for (int depth = 1; cur && depth <= 16; depth++) {
        if ([cur isKindOfClass:UIScrollView.class] ||
            [cur isKindOfClass:UITableView.class] ||
            [cur isKindOfClass:UICollectionView.class] ||
            [cur isKindOfClass:UIWindow.class]) {
            break;
        }
        CGSize cs = cur.bounds.size;
        if (cs.width >= 200.0 && cs.height >= 110.0 && cs.height < winH * 0.52) {
            // 1. Direct background on an ancestor card container (tinted fill, gradient, preserved dark, or drawRect backing)
            if (viewHasHighSatBg(cur) || viewHasPreservedDarkBg(cur) ||
                sampleRenderedLayerContentsIsDarkOrTinted(cur, NO)) {
                found = YES;
                break;
            }
            // 2. Sibling background view painted behind v's branch (covers full-width ~92% cards as well as inset cards!)
            NSArray<UIView *> *subs = cur.subviews;
            NSUInteger branchIdx = [subs indexOfObjectIdenticalTo:branch];
            if (branchIdx != NSNotFound && branchIdx > 0) {
                CGRect vInCur = [cur convertRect:v.bounds fromView:v];
                CGFloat vArea = vInCur.size.width * vInCur.size.height;
                if (vArea > 1.0) {
                    for (NSUInteger i = 0; i < branchIdx; i++) {
                        UIView *sib = subs[i];
                        if (isInsideOwnView(sib) || sib.hidden || sib.alpha < 0.2) continue;
                        CGRect inter = CGRectIntersection(vInCur, sib.frame);
                        if (CGRectIsNull(inter) || (inter.size.width * inter.size.height) < vArea * 0.45) continue;
                        if (subtreeHasDarkOrColoredCardBg(sib, cs, 0)) {
                            found = YES;
                            break;
                        }
                    }
                    if (found) break;
                }
            }
        }
        if ([cur isKindOfClass:UICollectionViewCell.class] || [cur isKindOfClass:UITableViewCell.class]) {
            break;
        }
        branch = cur;
        cur = cur.superview;
    }
    setFrameSurfaceFlags(v, EeveeSurfPromoKnown | (found ? EeveeSurfPromoYes : 0));
    return found;
}

static BOOL isOverColoredOrPhotoSurface(UIView *v) {
    if (!v) return NO;
    uint64_t cached = getFrameSurfaceFlags(v);
    if (cached & EeveeSurfOverColoredKnown) {
        return (cached & EeveeSurfOverColoredYes) != 0;
    }
    // Liquid Glass mini player sits on translucent light glass (background intercepted), so its labels/icons turn dark.
    // Stock (non-glass) mini player retains Spotify's dark album-tinted card; keep white text/icons whenever the card is dark!
    if (isInsideNowPlayingBar(v)) {
        BOOL npbRes = isInsideGlassNowPlayingBar(v) ? NO : isStockNowPlayingBarOnDarkSurface(v);
        setFrameSurfaceFlags(v, EeveeSurfOverColoredKnown | (npbRes ? EeveeSurfOverColoredYes : 0));
        return npbRes;
    }
    if (isOverFullBleedMediaCard(v) || isInsideBrowseCategoryCard(v) || isInsideDarkOrColoredPromoCard(v)) {
        setFrameSurfaceFlags(v, EeveeSurfOverColoredKnown | EeveeSurfOverColoredYes);
        return YES;
    }

    UIWindow *win = v.window;
    CGFloat winW = win ? win.bounds.size.width : 400.0;
    CGFloat winH = win ? win.bounds.size.height : 844.0;

    BOOL found = NO;
    UIView *branch = v;
    UIView *cur = v;
    for (int depth = 0; cur && depth < 16; depth++) {
        if ([cur isKindOfClass:UIScrollView.class] ||
            [cur isKindOfClass:UITableView.class] ||
            [cur isKindOfClass:UICollectionView.class] ||
            [cur isKindOfClass:UIWindow.class]) {
            break;
        }
        if ((getClassFlags(cur.class) & (EeveeClsFlagBrowseCard | EeveeClsFlagBrowsePage)) != 0) {
            found = YES;
            break;
        }
        if (viewHasHighSatBg(cur)) {
            found = YES;
            break;
        }
        if (cur.bounds.size.height < winH * 0.52 && viewHasPreservedDarkBg(cur)) {
            found = YES;
            break;
        }

        if (depth > 0 && cur.bounds.size.width < winW * 0.78 && cur.bounds.size.height >= 40.0 && cur.bounds.size.height < winH * 0.45) {
            CGRect vInCur = [cur convertRect:v.bounds fromView:v];
            CGFloat vArea = vInCur.size.width * vInCur.size.height;
            if (vArea > 1.0) {
                for (UIView *sib in cur.subviews) {
                    if (sib == v || sib == branch || isInsideOwnView(sib) || sib.hidden || sib.alpha < 0.2) continue;
                    if ((viewHasHighSatBg(sib) || viewHasPreservedDarkBg(sib)) &&
                        sib.bounds.size.width >= cur.bounds.size.width * 0.75) {
                        CGRect inter = CGRectIntersection(vInCur, sib.frame);
                        if (!CGRectIsNull(inter) && (inter.size.width * inter.size.height) >= vArea * 0.45) {
                            found = YES;
                            break;
                        }
                    }
                    if ([sib isKindOfClass:UIImageView.class]) {
                        UIImageView *iv = (UIImageView *)sib;
                        if (iv.image && iv.bounds.size.width >= 68.0 && iv.bounds.size.height >= 68.0) {
                            CGRect inter = CGRectIntersection(vInCur, iv.frame);
                            if (!CGRectIsNull(inter) && (inter.size.width * inter.size.height) >= vArea * 0.50) {
                                found = YES;
                                break;
                            }
                        }
                    }
                    if ([sib.layer isKindOfClass:CAGradientLayer.class] &&
                        gradientLayerHasDarkOrTintedSurface((CAGradientLayer *)sib.layer) &&
                        sib.bounds.size.width >= 68.0 && sib.bounds.size.height >= 40.0) {
                        CGRect inter = CGRectIntersection(vInCur, sib.frame);
                        if (!CGRectIsNull(inter) && (inter.size.width * inter.size.height) >= vArea * 0.50) {
                            found = YES;
                            break;
                        }
                    }
                }
                if (found) break;
            }
        }
        if ([cur isKindOfClass:UICollectionViewCell.class] || [cur isKindOfClass:UITableViewCell.class]) {
            break;
        }
        branch = cur;
        cur = cur.superview;
    }
    setFrameSurfaceFlags(v, EeveeSurfOverColoredKnown | (found ? EeveeSurfOverColoredYes : 0));
    return found;
}

#pragma mark - Color Mapping

static BOOL isWhiteSearchBarCard(UIView *v, UIColor *origColor) {
    if (!v || !origColor) return NO;
    CGSize s = v.bounds.size;
    if (s.width < 220.0 || s.height < 34.0 || s.height > 58.0) return NO;
    CGFloat r = 0, g = 0, b = 0, a = 0;
    if (!isColorVisible(origColor, &r, &g, &b, &a)) return NO;
    if (a < 0.90 || MIN(r, MIN(g, b)) < 0.94) return NO;
    __block BOOL looksLikeSearchBar = NO;
    forEachView(v, ^(UIView *sub, BOOL *stop) {
        if ([sub isKindOfClass:UILabel.class]) {
            NSString *txt = ((UILabel *)sub).text ?: @"";
            if ([txt containsString:@"想听什么"] || [txt.lowercaseString containsString:@"what do you want"] ||
                [txt containsString:@"搜索"] || [txt.lowercaseString containsString:@"search"]) {
                looksLikeSearchBar = YES;
                *stop = YES;
            }
        }
    });
    return looksLikeSearchBar;
}

static BOOL isWhiteActionPillButton(UIView *v, UIColor *origColor) {
    if (!v || !origColor) return NO;
    CGSize s = v.bounds.size;
    if (s.width < 64.0 || s.width > 340.0 || s.height < 30.0 || s.height > 58.0) return NO;
    if (v.layer.cornerRadius < 12.0 && ![v isKindOfClass:UIButton.class]) return NO;
    CGFloat r = 0, g = 0, b = 0, a = 0;
    if (!isColorVisible(origColor, &r, &g, &b, &a)) return NO;
    if (a < 0.90 || MIN(r, MIN(g, b)) < 0.94) return NO;
    for (UIView *cur = v; cur; cur = cur.superview) {
        if (getClassFlags(cur.class) & EeveeClsFlagSettingsButton) {
            return YES;
        }
        if ([cur isKindOfClass:UITableViewCell.class] || [cur isKindOfClass:UICollectionViewCell.class]) break;
    }
    if (v.layer.cornerRadius >= s.height * 0.35 && ([v isKindOfClass:UIButton.class] || [v.superview isKindOfClass:UIButton.class])) {
        return YES;
    }
    return NO;
}

static BOOL looksLikeCardOrPillSurface(UIView * _Nullable view, CGSize size) {
    if (!view) return NO;
    UIWindow *win = view.window;
    CGFloat winW = win ? win.bounds.size.width : 400.0;
    if (size.width <= 0 || size.height <= 0) size = view.bounds.size;
    if (size.width < 26.0 || size.height < 24.0) return NO;
    if (size.width >= winW * 0.92 || size.height > 170.0) return NO;
    UIView *cur = view;
    for (int d = 0; cur && d < 3; d++) {
        if ([cur isKindOfClass:UIButton.class] || [cur isKindOfClass:UIControl.class]) return YES;
        if (cur.layer.cornerRadius >= 6.0) return YES;
        if (getClassFlags(cur.class) & (EeveeClsFlagPillOrCard | EeveeClsFlagChipNamed | EeveeClsFlagToolbarChip)) {
            return YES;
        }
        if ([cur isKindOfClass:UICollectionViewCell.class] || [cur isKindOfClass:UITableViewCell.class]) {
            break;
        }
        cur = cur.superview;
    }
    return NO;
}

static BOOL looksLikeStandaloneLightPageChip(UIView * _Nullable view, CGSize size) {
    if (!view) return NO;
    if (size.width <= 0.0 || size.height <= 0.0) size = view.bounds.size;
    if (size.width < 26.0 || size.width > 240.0 || size.height < 24.0 || size.height > 46.0) {
        return NO;
    }
    BOOL capsuleShape = (view.layer.cornerRadius >= size.height * 0.35) ||
                        (view.superview && view.superview.layer.cornerRadius >= size.height * 0.35);
    BOOL chipNamed = NO;
    UIView *cur = view;
    for (int d = 0; cur && d < 5; d++) {
        if (getClassFlags(cur.class) & (EeveeClsFlagChipNamed | EeveeClsFlagToolbarChip)) {
            chipNamed = YES;
            break;
        }
        cur = cur.superview;
    }
    if (!capsuleShape && !chipNamed) return NO;
    if (isInsideOwnView(view) ||
        isInsideNowPlayingBar(view) || isInsideVisibleStockTabBar(view) ||
        isInsideSheetContainer(view) || isInsideBrowseCategoryCard(view) ||
        isOverFullBleedMediaCard(view) || isInsideDarkOrColoredPromoCard(view)) {
        return NO;
    }
    if (viewContainsLabel(view) || (view.superview && viewContainsLabel(view.superview))) {
        return YES;
    }
    return ([view isKindOfClass:UIControl.class] || (view.superview && [view.superview isKindOfClass:UIControl.class]));
}

static UIColor * _Nullable mapLightBorderToDark(UIColor * _Nullable orig) {
    if (!orig) return nil;
    CGFloat r = 0, g = 0, b = 0, a = 0;
    if (!isColorVisible(orig, &r, &g, &b, &a)) return nil;
    if (a < 0.15) return nil;
    CGFloat maxC = MAX(r, MAX(g, b));
    CGFloat minC = MIN(r, MIN(g, b));
    if ((maxC - minC) > 0.12) return nil;
    CGFloat luma = 0.299 * r + 0.587 * g + 0.114 * b;
    if (luma < 0.45) return nil;
    return [UIColor colorWithWhite:0.0 alpha:MIN(0.30, MAX(a * 0.34, 0.20))];
}

static UIColor * _Nullable mapDarkBgToLightSized(UIColor * _Nullable orig, UIView * _Nullable view, CGSize explicitSize) {
    if (!orig) return nil;
    CGFloat r = 0, g = 0, b = 0, a = 0;
    if (!isColorVisible(orig, &r, &g, &b, &a)) return nil;

    CGFloat maxC = MAX(r, MAX(g, b));
    CGFloat minC = MIN(r, MIN(g, b));
    CGFloat chroma = maxC - minC;
    CGFloat luma = 0.299 * r + 0.587 * g + 0.114 * b;

    if (view) {
        uint64_t cf = getClassFlags(view.class);
        if (cf & EeveeClsFlagDimming) {
            if (isInsideBrowseCategoryCard(view) || isOverFullBleedMediaCard(view) || isInsideDarkOrColoredPromoCard(view)) {
                return nil;
            }
            // Soften heavy dark-mode sheet dimming (e.g. black 0.70) to Apple light-mode dimming (black 0.28)
            if (chroma <= 0.09 && luma <= 0.15 && a > 0.35 && a <= 0.92) {
                return [UIColor colorWithWhite:0.0 alpha:0.28];
            }
            return nil;
        }
        if ((cf & EeveeClsFlagBackdrop) && a < 0.85) {
            return nil;
        }
        if (chroma > 0.09) return nil;
        if (a >= 0.90 && minC >= 0.94) {
            if (isInsideBrowseCategoryCard(view) || isOverFullBleedMediaCard(view) || isInsideDarkOrColoredPromoCard(view)) {
                return nil;
            }
            CGSize whiteSz = (explicitSize.width > 0 && explicitSize.height > 0) ? explicitSize : view.bounds.size;
            if (isWhiteSearchBarCard(view, orig) || isWhiteActionPillButton(view, orig)) {
                return [UIColor colorWithRed:0.925 green:0.925 blue:0.945 alpha:1.0];
            }
            if (looksLikeStandaloneLightPageChip(view, whiteSz)) {
                return [UIColor colorWithRed:0.855 green:0.855 blue:0.882 alpha:1.0];
            }
            return nil;
        }
    } else {
        if (chroma > 0.09) return nil;
    }

    CGSize sz = (explicitSize.width > 0 && explicitSize.height > 0) ? explicitSize : (view ? view.bounds.size : CGSizeZero);

    // Quick rejection before running expensive card/promo/sheet checks when no branch below can match
    BOOL canMatchGrabber = (view && luma >= 0.45 && sz.height >= 2.5 && sz.height <= 7.0 && sz.width >= 24.0 && sz.width <= 72.0);
    BOOL canMatchDivider = (view && luma <= 0.32 && a >= 0.50 && sz.height > 0.0 && sz.height <= 2.0 && sz.width >= 100.0);
    BOOL canMatchLightWash = (luma >= 0.85 && a >= 0.04 && a <= 0.26);
    BOOL canMatchSheetCanvas = (view && luma <= 0.26 && a >= 0.12 && sz.height > 12.0 && sz.width >= 150.0);
    BOOL canMatchChip = (view && sz.width >= 26.0 && sz.width <= 240.0 && sz.height >= 24.0 && sz.height <= 46.0 &&
                         ((a >= 0.55 && luma <= 0.78) || (a >= 0.16 && a < 0.55 && luma <= 0.50)));
    BOOL canMatchDarkFill = (a >= 0.55 && luma <= 0.32);

    if (!canMatchGrabber && !canMatchDivider && !canMatchLightWash && !canMatchSheetCanvas && !canMatchChip && !canMatchDarkFill) {
        return nil;
    }

    if (view) {
        if (isInsideBrowseCategoryCard(view) || isOverFullBleedMediaCard(view) || isInsideDarkOrColoredPromoCard(view)) {
            return nil; // Preserve dark & colorful category cards, full-bleed media banners, and Home promo cards!
        }
    }

    if (canMatchGrabber) {
        return [UIColor colorWithWhite:0.0 alpha:0.20];
    }

    // Crisp hairline list dividers (both on white pages and inside translucent Liquid Glass sheets)
    if (canMatchDivider) {
        return [UIColor colorWithWhite:0.0 alpha:0.10];
    }

    if (canMatchLightWash) {
        return [UIColor colorWithWhite:0.0 alpha:MIN(0.14, MAX(a * 0.95, 0.055))];
    }

    // Unified Liquid Glass sheets: clear full-width dark backdrops/containers
    if (canMatchSheetCanvas && isSheetBackdropCanvas(view, sz)) {
        return UIColor.clearColor;
    }

    // Standalone filter/category chip pills on light pages
    if (canMatchChip && looksLikeStandaloneLightPageChip(view, sz)) {
        return [UIColor colorWithRed:0.922 green:0.922 blue:0.945 alpha:1.0];
    }

    if (!canMatchDarkFill) return nil;

    // Rounded cards & pill buttons
    if (looksLikeCardOrPillSurface(view, sz)) {
        if (luma <= 0.175) {
            return [UIColor colorWithRed:0.933 green:0.933 blue:0.953 alpha:a];
        }
        return [UIColor colorWithRed:0.902 green:0.902 blue:0.925 alpha:a];
    }

    if (luma <= 0.088) {
        return [UIColor colorWithWhite:1.0 alpha:a];
    } else if (luma <= 0.175) {
        return [UIColor colorWithRed:0.937 green:0.937 blue:0.957 alpha:a];
    } else {
        return [UIColor colorWithRed:0.902 green:0.902 blue:0.925 alpha:a];
    }
}

static UIColor * _Nullable mapDarkBgToLight(UIColor * _Nullable orig, UIView * _Nullable view) {
    return mapDarkBgToLightSized(orig, view, view ? view.bounds.size : CGSizeZero);
}

static UIColor * _Nullable mapLightTextToDark(UIColor * _Nullable orig) {
    if (!orig) return nil;
    CGFloat r = 0, g = 0, b = 0, a = 0;
    if (!isColorVisible(orig, &r, &g, &b, &a)) return nil;
    if (a < 0.22) return nil;
    CGFloat maxC = MAX(r, MAX(g, b));
    CGFloat minC = MIN(r, MIN(g, b));
    if ((maxC - minC) > 0.11) return nil;
    CGFloat luma = 0.299 * r + 0.587 * g + 0.114 * b;
    if (luma < 0.34) return nil;

    if (luma >= 0.72) {
        return [UIColor colorWithWhite:0.05 alpha:MIN(1.0, MAX(a, 0.95))];
    } else {
        return [UIColor colorWithWhite:0.24 alpha:MIN(1.0, MAX(a, 0.88))];
    }
}

static UIColor * _Nullable mapLightTextToDarkForView(UIColor * _Nullable orig, UIView * _Nullable view) {
    if (!orig) return nil;
    if (view && isInsideVisibleStockTabBar(view)) {
        CGFloat r = 0, g = 0, b = 0, a = 0;
        if (!isColorVisible(orig, &r, &g, &b, &a)) return nil;
        if (a < 0.22) return nil;
        CGFloat maxC = MAX(r, MAX(g, b));
        CGFloat minC = MIN(r, MIN(g, b));
        if ((maxC - minC) > 0.11) return nil;
        CGFloat luma = 0.299 * r + 0.587 * g + 0.114 * b;
        // Threshold 0.50 keeps mapped unselected gray (0.42) and selected black (0.04) idempotent on repeat passes.
        if (luma < 0.50) return nil;
        if (luma >= 0.85) {
            return [UIColor colorWithWhite:0.04 alpha:MIN(1.0, MAX(a, 0.98))];
        }
        return [UIColor colorWithWhite:0.42 alpha:MIN(1.0, MAX(a, 0.94))];
    }
    return mapLightTextToDark(orig);
}

static BOOL isPrimaryNowPlayingTextColor(UIColor * _Nullable orig) {
    if (!orig) return YES;
    CGFloat r = 0, g = 0, b = 0, a = 0;
    if (!isColorVisible(orig, &r, &g, &b, &a)) return YES;
    CGFloat luma = 0.299 * r + 0.587 * g + 0.114 * b;
    return (luma >= 0.82 && a >= 0.85);
}

static UIFont * _Nullable mappedLightNowPlayingFont(UIFont * _Nullable origFont, BOOL isPrimary) {
    if (!origFont) return nil;
    CGFloat pt = origFont.pointSize;
    if (pt < 8.0 || pt > 28.0) return nil;
    UIFontWeight targetWeight = isPrimary ? UIFontWeightSemibold : UIFontWeightMedium;
    return [UIFont systemFontOfSize:pt weight:targetWeight];
}

static BOOL attributedStringHasExplicitFont(NSAttributedString * _Nullable attr) {
    if (!attr || attr.length == 0) return NO;
    __block BOOL hasFont = NO;
    [attr enumerateAttribute:NSFontAttributeName
                     inRange:NSMakeRange(0, attr.length)
                     options:0
                  usingBlock:^(id value, NSRange range, BOOL *stop) {
        (void)range;
        if ([value isKindOfClass:UIFont.class]) {
            hasFont = YES;
            *stop = YES;
        }
    }];
    return hasFont;
}

static void applyLightFontToNowPlayingLabel(UILabel *lbl, UIColor * _Nullable origColor) {
    if (!lbl || !isInsideNowPlayingBar(lbl) || isObjectPinned(lbl)) return;
    // Never mutate lbl.font when attributedText carries explicit per-run fonts (e.g. Spotify's
    // SPTEncoreLabel keeps UIKit's default 17pt on lbl.font while drawing 12/13pt via attributedText;
    // touching lbl.font would overwrite attributedText runs and blow up the font size to 17pt!).
    if (attributedStringHasExplicitFont(lbl.attributedText)) return;
    UIFont *baseFont = objc_getAssociatedObject(lbl, &kOrigFontKey) ?: lbl.font;
    if (!baseFont) return;
    BOOL isPrimary = isPrimaryNowPlayingTextColor(origColor ?: (objc_getAssociatedObject(lbl, &kOrigTextColorKey) ?: lbl.textColor));
    UIFont *boldFont = mappedLightNowPlayingFont(baseFont, isPrimary);
    if (!boldFont) return;
    if (!objc_getAssociatedObject(lbl, &kOrigFontKey)) {
        objc_setAssociatedObject(lbl, &kOrigFontKey, baseFont, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if (![lbl.font isEqual:boldFont]) {
        lbl.font = boldFont;
    }
}

static NSAttributedString * _Nullable mapAttributedTextToLightForView(NSAttributedString *orig, UIView * _Nullable view) {
    if (!orig || orig.length == 0) return nil;
    BOOL inNowPlayingBar = (view != nil && isInsideNowPlayingBar(view));
    __block BOOL changed = NO;
    NSMutableAttributedString *mut = [orig mutableCopy];
    [orig enumerateAttributesInRange:NSMakeRange(0, orig.length)
                             options:0
                          usingBlock:^(NSDictionary<NSAttributedStringKey, id> *attrs, NSRange range, BOOL *stop) {
        (void)stop;
        UIColor *origFg = [attrs[NSForegroundColorAttributeName] isKindOfClass:UIColor.class]
            ? (UIColor *)attrs[NSForegroundColorAttributeName]
            : nil;
        if (origFg) {
            UIColor *mapped = mapLightTextToDarkForView(origFg, view);
            if (mapped) {
                if (inNowPlayingBar && !isPrimaryNowPlayingTextColor(origFg)) {
                    mapped = [UIColor colorWithWhite:0.26 alpha:0.92];
                }
                [mut addAttribute:NSForegroundColorAttributeName value:mapped range:range];
                changed = YES;
            }
        }
        if (inNowPlayingBar && [attrs[NSFontAttributeName] isKindOfClass:UIFont.class]) {
            UIFont *origFont = (UIFont *)attrs[NSFontAttributeName];
            UIColor *colorHint = origFg ?: ([view isKindOfClass:UILabel.class] ? ((UILabel *)view).textColor : nil);
            UIFont *boldFont = mappedLightNowPlayingFont(origFont, isPrimaryNowPlayingTextColor(colorHint));
            if (boldFont && ![origFont isEqual:boldFont]) {
                [mut addAttribute:NSFontAttributeName value:boldFont range:range];
                changed = YES;
            }
        }
    }];
    return changed ? mut : nil;
}

static NSDictionary<NSAttributedStringKey, id> * _Nullable mapTextAttributesToLightForView(NSDictionary<NSAttributedStringKey, id> * _Nullable attrs, UIView * _Nullable view) {
    if (attrs.count == 0) return nil;
    id fg = attrs[NSForegroundColorAttributeName];
    if (![fg isKindOfClass:UIColor.class]) return nil;
    UIColor *mapped = mapLightTextToDarkForView((UIColor *)fg, view);
    if (!mapped) return nil;
    NSMutableDictionary<NSAttributedStringKey, id> *mut = [attrs mutableCopy];
    mut[NSForegroundColorAttributeName] = mapped;
    return [mut copy];
}

static void applyLightTextAttributesOnTextField(UITextField *tf) {
    if (!tf) return;
    UIColor *liveTC = tf.textColor;
    UIColor *mappedLive = mapLightTextToDarkForView(liveTC, tf);
    if (mappedLive) {
        objc_setAssociatedObject(tf, &kOrigTextColorKey, liveTC, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        tf.textColor = mappedLive;
    } else if (!liveTC) {
        UIColor *savedTC = objc_getAssociatedObject(tf, &kOrigTextColorKey);
        UIColor *mappedSaved = mapLightTextToDarkForView(savedTC, tf);
        if (mappedSaved) {
            tf.textColor = mappedSaved;
        }
    }

    NSDictionary<NSAttributedStringKey, id> *defAttrs = tf.defaultTextAttributes;
    NSDictionary<NSAttributedStringKey, id> *mappedDef = mapTextAttributesToLightForView(defAttrs, tf);
    if (mappedDef) {
        if (!objc_getAssociatedObject(tf, &kOrigDefaultTextAttrsKey)) {
            objc_setAssociatedObject(tf, &kOrigDefaultTextAttrsKey, [defAttrs copy], OBJC_ASSOCIATION_COPY_NONATOMIC);
        }
        tf.defaultTextAttributes = mappedDef;
    }

    NSDictionary<NSAttributedStringKey, id> *typAttrs = tf.typingAttributes;
    NSDictionary<NSAttributedStringKey, id> *mappedTyp = mapTextAttributesToLightForView(typAttrs, tf);
    if (mappedTyp) {
        if (!objc_getAssociatedObject(tf, &kOrigTypingAttrsKey)) {
            objc_setAssociatedObject(tf, &kOrigTypingAttrsKey, [typAttrs copy], OBJC_ASSOCIATION_COPY_NONATOMIC);
        }
        tf.typingAttributes = mappedTyp;
    }

    // Never touch attributedText during IME composition (e.g. Pinyin markedTextRange) and never overwrite
    // the user's latest query with a stale cached string; only remap bright foreground colors in place.
    if (!tf.markedTextRange && tf.attributedText.length > 0) {
        NSAttributedString *mappedAttr = mapAttributedTextToLightForView(tf.attributedText, tf);
        if (mappedAttr) {
            UITextRange *sel = tf.selectedTextRange;
            tf.attributedText = mappedAttr;
            if (sel) tf.selectedTextRange = sel;
        }
    }

    NSAttributedString *basePH = objc_getAssociatedObject(tf, &kOrigAttrTextKey) ?: tf.attributedPlaceholder;
    if (basePH.length > 0) {
        NSAttributedString *mappedPH = mapAttributedTextToLightForView(basePH, tf);
        if (mappedPH) {
            if (!objc_getAssociatedObject(tf, &kOrigAttrTextKey)) {
                objc_setAssociatedObject(tf, &kOrigAttrTextKey, [basePH copy], OBJC_ASSOCIATION_COPY_NONATOMIC);
            }
            tf.attributedPlaceholder = mappedPH;
        }
    }
}

static void applyLightTextAttributesOnTextView(UITextView *tv) {
    if (!tv) return;
    UIColor *liveTC = tv.textColor;
    UIColor *mappedLive = mapLightTextToDarkForView(liveTC, tv);
    if (mappedLive) {
        objc_setAssociatedObject(tv, &kOrigTextColorKey, liveTC, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        tv.textColor = mappedLive;
    } else if (!liveTC) {
        UIColor *savedTC = objc_getAssociatedObject(tv, &kOrigTextColorKey);
        UIColor *mappedSaved = mapLightTextToDarkForView(savedTC, tv);
        if (mappedSaved) {
            tv.textColor = mappedSaved;
        }
    }

    NSDictionary<NSAttributedStringKey, id> *typAttrs = tv.typingAttributes;
    NSDictionary<NSAttributedStringKey, id> *mappedTyp = mapTextAttributesToLightForView(typAttrs, tv);
    if (mappedTyp) {
        if (!objc_getAssociatedObject(tv, &kOrigTypingAttrsKey)) {
            objc_setAssociatedObject(tv, &kOrigTypingAttrsKey, [typAttrs copy], OBJC_ASSOCIATION_COPY_NONATOMIC);
        }
        tv.typingAttributes = mappedTyp;
    }

    if (!tv.markedTextRange && tv.attributedText.length > 0) {
        NSAttributedString *mappedAttr = mapAttributedTextToLightForView(tv.attributedText, tv);
        if (mappedAttr) {
            NSRange sel = tv.selectedRange;
            tv.attributedText = mappedAttr;
            if (sel.location != NSNotFound && sel.location + sel.length <= tv.attributedText.length) {
                tv.selectedRange = sel;
            }
        }
    }
}

static BOOL isSmallMonochromeWhiteIcon(UIImage * _Nullable img) {
    if (!img) return NO;
    if (img.renderingMode == UIImageRenderingModeAlwaysTemplate) return NO;
    // 9-slice stretchable pill/card background images (e.g. Settings "Log out" button) are NOT small icons!
    if (!UIEdgeInsetsEqualToEdgeInsets(img.capInsets, UIEdgeInsetsZero)) return NO;
    CGSize ptSize = img.size;
    if (ptSize.width < 6.0 || ptSize.height < 6.0 || ptSize.width > 56.0 || ptSize.height > 56.0) {
        return NO;
    }
    if (!img.CGImage && !NSThread.isMainThread) return NO;
    NSNumber *cached = objc_getAssociatedObject(img, &kIsWhiteIconCacheKey);
    if (cached) return cached.boolValue;

    initStaticCachesOnce();
    if (!sDeviceRGBSpace) return NO;
    const int dim = 16;
    uint8_t pixels[16 * 16 * 4];
    memset(pixels, 0, sizeof(pixels));
    CGContextRef ctx = CGBitmapContextCreate(pixels, dim, dim, 8, dim * 4, sDeviceRGBSpace, kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
    if (!ctx) return NO;

    if (img.CGImage) {
        CGContextDrawImage(ctx, CGRectMake(0, 0, dim, dim), img.CGImage);
    } else {
        UIGraphicsPushContext(ctx);
        [img drawInRect:CGRectMake(0, 0, dim, dim)];
        UIGraphicsPopContext();
    }
    CGContextRelease(ctx);

    int opaqueCount = 0;
    int whiteMonoCount = 0;
    for (int i = 0; i < dim * dim; i++) {
        uint8_t r = pixels[i * 4 + 0];
        uint8_t g = pixels[i * 4 + 1];
        uint8_t b = pixels[i * 4 + 2];
        uint8_t a = pixels[i * 4 + 3];
        if (a < 48) continue;
        opaqueCount++;
        int ur = MIN(255, (int)r * 255 / (int)a);
        int ug = MIN(255, (int)g * 255 / (int)a);
        int ub = MIN(255, (int)b * 255 / (int)a);
        int maxC = MAX(ur, MAX(ug, ub));
        int minC = MIN(ur, MIN(ug, ub));
        if (minC >= 150 && (maxC - minC) <= 36) {
            whiteMonoCount++;
        }
    }

    BOOL result = (opaqueCount >= 2 && opaqueCount <= (int)(dim * dim * 0.92) &&
                   ((float)whiteMonoCount / (float)opaqueCount) >= 0.85f);
    objc_setAssociatedObject(img, &kIsWhiteIconCacheKey, @(result), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return result;
}

static NSArray * _Nullable mappedLightGradientColors(NSArray *origColors, CAGradientLayer *gl, UIView *owner) {
    if (origColors.count == 0 || !owner) return nil;

    UIWindow *win = owner.window;
    CGFloat winW = win ? win.bounds.size.width : 400.0;
    CGFloat w = MAX(gl.bounds.size.width, owner.bounds.size.width);
    CGFloat h = MAX(gl.bounds.size.height, owner.bounds.size.height);
    BOOL isNamedHeaderGrad = (getClassFlags(owner.class) & EeveeClsFlagHeaderGradient) != 0;
    BOOL insideCell = NO;
    for (UIView *p = owner.superview; p && p != win; p = p.superview) {
        if ([p isKindOfClass:UICollectionViewCell.class] || [p isKindOfClass:UITableViewCell.class]) {
            insideCell = YES;
            break;
        }
    }
    BOOL isVisibleStockTabBarGrad = isInsideVisibleStockTabBar(owner);
    BOOL isHorizontalEdgeFade = (w > 0.0 && w <= 36.0 && h > 0.0 && h <= 56.0 &&
                                 fabs(gl.startPoint.y - gl.endPoint.y) < 0.15 &&
                                 fabs(gl.startPoint.x - gl.endPoint.x) > 0.5);
    BOOL isNeutralDarkFade = isNeutralDarkFadeScrimGradient(origColors);
    BOOL isInsetPromoCardGrad = (insideCell && !isNeutralDarkFade && !isHorizontalEdgeFade && !isVisibleStockTabBarGrad &&
                                 w >= 180.0 && w < winW - 8.0 && h >= 110.0 &&
                                 h < (win ? win.bounds.size.height : 844.0) * 0.52);
    if (isInsetPromoCardGrad) {
        return nil; // Preserve original tinted/dark gradient on inset promo cards (e.g. Home "Made For You" cards)
    }
    BOOL isWideAtmosphereHeader = (!isNeutralDarkFade && !isHorizontalEdgeFade && !isVisibleStockTabBarGrad &&
                                   ((w >= winW * 0.65 && h >= 72.0) ||
                                    (isNamedHeaderGrad && !insideCell) ||
                                    (origColors.count >= 4 && !insideCell && (w == 0.0 || w >= winW * 0.65))));
    if (!isWideAtmosphereHeader && !isNeutralDarkFade && !isHorizontalEdgeFade && !isVisibleStockTabBarGrad && colorsArrayHasSpotifyGreen(origColors)) {
        return nil;
    }

    BOOL changed = NO;
    NSMutableArray *mapped = [NSMutableArray arrayWithCapacity:origColors.count];
    for (id cgObj in origColors) {
        CGColorRef cg = (__bridge CGColorRef)cgObj;
        CGFloat r = 0, g = 0, b = 0, a = 0;
        if (!extractCGColorRGBA(cg, &r, &g, &b, &a)) {
            [mapped addObject:cgObj];
            continue;
        }
        CGFloat maxC = MAX(r, MAX(g, b));
        CGFloat minC = MIN(r, MIN(g, b));
        CGFloat luma = 0.299 * r + 0.587 * g + 0.114 * b;

        if (isHorizontalEdgeFade || isVisibleStockTabBarGrad || isNeutralDarkFade) {
            if (luma <= 0.35 && (maxC - minC) <= 0.18) {
                changed = YES;
                [mapped addObject:(__bridge id)[UIColor colorWithWhite:1.0 alpha:a].CGColor];
            } else {
                [mapped addObject:cgObj];
            }
            continue;
        }

        if (a <= 0.04) {
            if ((luma <= 0.35 && (maxC - minC) <= 0.18) || (isWideAtmosphereHeader && luma < 0.85)) {
                changed = YES;
                [mapped addObject:(__bridge id)[UIColor colorWithWhite:1.0 alpha:a].CGColor];
            } else {
                [mapped addObject:cgObj];
            }
            continue;
        }

        if (isWideAtmosphereHeader) {
            if (luma <= 0.17 && (maxC - minC) <= 0.24) {
                changed = YES;
                [mapped addObject:(__bridge id)[UIColor colorWithWhite:1.0 alpha:a].CGColor];
            } else if (luma < 0.82) {
                changed = YES;
                CGFloat pr = 0.78 + r * 0.22;
                CGFloat pg = 0.78 + g * 0.22;
                CGFloat pb = 0.78 + b * 0.22;
                [mapped addObject:(__bridge id)[UIColor colorWithRed:pr green:pg blue:pb alpha:a].CGColor];
            } else {
                [mapped addObject:cgObj];
            }
        } else {
            UIColor *u = [UIColor colorWithCGColor:cg];
            UIColor *m = mapDarkBgToLight(u, owner);
            if (m) {
                changed = YES;
                [mapped addObject:(__bridge id)m.CGColor];
            } else if (luma < 0.25 && a <= 0.55) {
                changed = YES;
                [mapped addObject:(__bridge id)[UIColor colorWithWhite:1.0 alpha:a].CGColor];
            } else {
                [mapped addObject:cgObj];
            }
        }
    }
    return changed ? mapped : nil;
}

#pragma mark - Apply & Restore

static CGSize shapeLayerEffectiveSize(CAShapeLayer *sh, UIView * _Nullable owner) {
    CGRect localBox = sh.bounds;
    if (sh.path) {
        CGRect bb = CGPathGetPathBoundingBox(sh.path);
        if (!CGRectIsEmpty(bb) && !CGRectIsInfinite(bb)) {
            if (localBox.size.width <= 1.0 && localBox.size.height <= 1.0) {
                localBox = bb;
            } else {
                localBox.size.width = MAX(localBox.size.width, bb.size.width);
                localBox.size.height = MAX(localBox.size.height, bb.size.height);
            }
        }
    }
    CGSize sz = localBox.size;
    // Convert nested Lottie/vector layer coordinates into owner.layer points so scaled artboards
    // (e.g. a 96x96 Lottie path scaled to 24x24 inside a button) are measured at their visual size!
    if (owner && owner.layer && sh != owner.layer && sz.width > 0.5 && sz.height > 0.5) {
        CGRect inOwner = [sh convertRect:localBox toLayer:owner.layer];
        if (!CGRectIsInfinite(inOwner) && !CGRectIsNull(inOwner) &&
            inOwner.size.width > 0.5 && inOwner.size.height > 0.5) {
            sz = inOwner.size;
        }
    }
    if (owner) {
        if (sz.width <= 1.0) sz.width = owner.bounds.size.width;
        if (sz.height <= 1.0) sz.height = owner.bounds.size.height;
    }
    return sz;
}

static void restoreShapeLayer(CAShapeLayer *sh) {
    if (!sh) return;
    UIColor *origFill = objc_getAssociatedObject(sh, &kOrigShapeFillKey);
    if (origFill) {
        sh.fillColor = origFill.CGColor;
        objc_setAssociatedObject(sh, &kOrigShapeFillKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    UIColor *origStroke = objc_getAssociatedObject(sh, &kOrigShapeStrokeKey);
    if (origStroke) {
        sh.strokeColor = origStroke.CGColor;
        objc_setAssociatedObject(sh, &kOrigShapeStrokeKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    NSDictionary<NSString *, CAAnimation *> *origAnims = objc_getAssociatedObject(sh, &kOrigShapeAnimsKey);
    if (origAnims.count > 0) {
        for (NSString *key in origAnims) {
            CAAnimation *origAnim = origAnims[key];
            if (origAnim) {
                [sh addAnimation:[origAnim copy] forKey:key];
            }
        }
        objc_setAssociatedObject(sh, &kOrigShapeAnimsKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
}

static BOOL isEncoreBackgroundShapeLayer(CAShapeLayer *sh) {
    if (!sh) return NO;
    return (getClassFlags(sh.class) & EeveeClsFlagBackgroundLayer) != 0;
}

static BOOL isPillButtonHostView(UIView *owner) {
    if (!owner) return NO;
    UIView *cur = owner;
    for (int depth = 0; cur && depth < 3; depth++) {
        BOOL hasLbl = viewContainsLabel(cur);
        CGSize bs = cur.bounds.size;
        // Pure square icon buttons (e.g. 44x44 mini player "+" button) have NO text label and must NOT be classified as pill backgrounds!
        BOOL isHorizontalPill = (bs.width >= 68.0 && bs.height >= 26.0 && bs.width > bs.height * 1.35);
        if ([cur isKindOfClass:UIButton.class] && (hasLbl || isHorizontalPill)) return YES;
        if ((getClassFlags(cur.class) & EeveeClsFlagEncoreButton) && (hasLbl || isHorizontalPill)) {
            return YES;
        }
        if ([cur isKindOfClass:UIControl.class] && hasLbl) {
            return YES;
        }
        cur = cur.superview;
    }
    return NO;
}

static BOOL cgColorsNearlyEqual(CGColorRef _Nullable a, CGColorRef _Nullable b) {
    if (a == b) return YES;
    if (!a || !b) return NO;
    CGFloat ar = 0, ag = 0, ab = 0, aa = 0;
    CGFloat br = 0, bg = 0, bb = 0, ba = 0;
    if (!extractCGColorRGBA(a, &ar, &ag, &ab, &aa)) return NO;
    if (!extractCGColorRGBA(b, &br, &bg, &bb, &ba)) return NO;
    return (fabs(ar - br) <= 0.008 && fabs(ag - bg) <= 0.008 &&
            fabs(ab - bb) <= 0.008 && fabs(aa - ba) <= 0.008);
}

static BOOL isSmallIconShapeLayer(CAShapeLayer *sh, UIView *owner, CGSize sz) {
    if (!sh || !owner || isEncoreBackgroundShapeLayer(sh)) return NO;
    // Visible stock TabBar Lottie icons initialize their CAShapeLayers at 0x0 before layout;
    // classify them as small icons immediately so frame 0 is never painted white!
    if (isInsideVisibleStockTabBar(owner) && sz.width <= 56.0 && sz.height <= 56.0) {
        return YES;
    }
    if (sz.width <= 0.0 || sz.height <= 0.0 || sz.width > 56.0 || sz.height > 56.0) return NO;
    if (isPillButtonHostView(owner)) {
        // Still allow small nested vector icons (<= 30pt) inside wider text+icon pill buttons,
        // while keeping full pill backgrounds (e.g. 54x32 "Log out") on the pill surface branch.
        if (sz.width <= 30.0 && sz.height <= 30.0 &&
            (owner.bounds.size.width >= sz.width + 14.0 || sh != owner.layer)) {
            return YES;
        }
        return NO;
    }
    return YES;
}

static BOOL animationContainsUnmappedLightColor(CAAnimation * _Nullable anim, UIView * _Nullable owner) {
    if (!anim) return NO;
    if ([anim isKindOfClass:CAAnimationGroup.class]) {
        for (CAAnimation *child in ((CAAnimationGroup *)anim).animations) {
            if (animationContainsUnmappedLightColor(child, owner)) return YES;
        }
        return NO;
    } else if ([anim isKindOfClass:CAKeyframeAnimation.class]) {
        CAKeyframeAnimation *kf = (CAKeyframeAnimation *)anim;
        if (![kf.keyPath isEqualToString:@"fillColor"] && ![kf.keyPath isEqualToString:@"strokeColor"]) return NO;
        for (id item in kf.values) {
            if (item && CFGetTypeID((__bridge CFTypeRef)item) == CGColorGetTypeID()) {
                if (mapLightTextToDarkForView([UIColor colorWithCGColor:(__bridge CGColorRef)item], owner) != nil) {
                    return YES;
                }
            }
        }
        return NO;
    } else if ([anim isKindOfClass:CABasicAnimation.class]) {
        CABasicAnimation *ba = (CABasicAnimation *)anim;
        if (![ba.keyPath isEqualToString:@"fillColor"] && ![ba.keyPath isEqualToString:@"strokeColor"]) return NO;
        id fromV = ba.fromValue;
        id toV = ba.toValue;
        if (fromV && CFGetTypeID((__bridge CFTypeRef)fromV) == CGColorGetTypeID()) {
            if (mapLightTextToDarkForView([UIColor colorWithCGColor:(__bridge CGColorRef)fromV], owner) != nil) return YES;
        }
        if (toV && CFGetTypeID((__bridge CFTypeRef)toV) == CGColorGetTypeID()) {
            if (mapLightTextToDarkForView([UIColor colorWithCGColor:(__bridge CGColorRef)toV], owner) != nil) return YES;
        }
        return NO;
    }
    return NO;
}

static CAAnimation * _Nullable mappedLightIconAnimation(CAAnimation *anim, UIView * _Nullable owner) {
    if (!anim) return nil;
    if ([anim isKindOfClass:CAAnimationGroup.class]) {
        CAAnimationGroup *grp = (CAAnimationGroup *)anim;
        if (grp.animations.count == 0) return nil;
        BOOL anyChanged = NO;
        NSMutableArray<CAAnimation *> *newAnims = [NSMutableArray arrayWithCapacity:grp.animations.count];
        for (CAAnimation *child in grp.animations) {
            CAAnimation *mappedChild = mappedLightIconAnimation(child, owner);
            if (mappedChild) {
                [newAnims addObject:mappedChild];
                anyChanged = YES;
            } else {
                [newAnims addObject:child];
            }
        }
        if (!anyChanged) return nil;
        CAAnimationGroup *copyGrp = [grp copy];
        copyGrp.animations = newAnims;
        return copyGrp;
    } else if ([anim isKindOfClass:CAKeyframeAnimation.class]) {
        CAKeyframeAnimation *kf = (CAKeyframeAnimation *)anim;
        NSString *kp = kf.keyPath;
        if (![kp isEqualToString:@"fillColor"] && ![kp isEqualToString:@"strokeColor"]) return nil;
        NSArray *vals = kf.values;
        if (vals.count == 0) return nil;
        BOOL changed = NO;
        NSMutableArray *mappedVals = [NSMutableArray arrayWithCapacity:vals.count];
        for (id item in vals) {
            if (item && CFGetTypeID((__bridge CFTypeRef)item) == CGColorGetTypeID()) {
                UIColor *u = [UIColor colorWithCGColor:(__bridge CGColorRef)item];
                UIColor *m = mapLightTextToDarkForView(u, owner);
                if (m) {
                    [mappedVals addObject:(__bridge id)m.CGColor];
                    changed = YES;
                    continue;
                }
            }
            [mappedVals addObject:item];
        }
        if (!changed) return nil;
        CAKeyframeAnimation *copyKf = [kf copy];
        copyKf.values = mappedVals;
        return copyKf;
    } else if ([anim isKindOfClass:CABasicAnimation.class]) {
        CABasicAnimation *ba = (CABasicAnimation *)anim;
        NSString *kp = ba.keyPath;
        if (![kp isEqualToString:@"fillColor"] && ![kp isEqualToString:@"strokeColor"]) return nil;
        BOOL changed = NO;
        id newFrom = ba.fromValue;
        id newTo = ba.toValue;
        if (newFrom && CFGetTypeID((__bridge CFTypeRef)newFrom) == CGColorGetTypeID()) {
            UIColor *m = mapLightTextToDarkForView([UIColor colorWithCGColor:(__bridge CGColorRef)newFrom], owner);
            if (m) { newFrom = (__bridge id)m.CGColor; changed = YES; }
        }
        if (newTo && CFGetTypeID((__bridge CFTypeRef)newTo) == CGColorGetTypeID()) {
            UIColor *m = mapLightTextToDarkForView([UIColor colorWithCGColor:(__bridge CGColorRef)newTo], owner);
            if (m) { newTo = (__bridge id)m.CGColor; changed = YES; }
        }
        if (!changed) return nil;
        CABasicAnimation *copyBa = [ba copy];
        copyBa.fromValue = newFrom;
        copyBa.toValue = newTo;
        return copyBa;
    }
    return nil;
}

static void applyLightThemeToShapeLayerAnimations(CAShapeLayer *sh, UIView * _Nullable owner) {
    NSArray<NSString *> *keys = sh.animationKeys;
    if (keys.count == 0) return;
    NSMutableDictionary<NSString *, CAAnimation *> *origMap = objc_getAssociatedObject(sh, &kOrigShapeAnimsKey);
    for (NSString *key in keys) {
        CAAnimation *curAnim = [sh animationForKey:key];
        if (!curAnim) continue;
        // Strictly idempotent for CAAnimationGroup, CAKeyframeAnimation & CABasicAnimation:
        // if the live animation already contains no unmapped light colors, NEVER re-add it (re-adding restarts Lottie and flickers!).
        if (!animationContainsUnmappedLightColor(curAnim, owner)) continue;
        CAAnimation *baseAnim = origMap[key] ?: curAnim;
        CAAnimation *mappedAnim = mappedLightIconAnimation(baseAnim, owner);
        if (!mappedAnim) continue;
        if (!origMap) {
            origMap = [NSMutableDictionary dictionary];
            objc_setAssociatedObject(sh, &kOrigShapeAnimsKey, origMap, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        if (!origMap[key]) origMap[key] = [baseAnim copy];
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        [sh addAnimation:mappedAnim forKey:key];
        [CATransaction commit];
    }
}

static void applyLightThemeToShapeLayer(CAShapeLayer *sh, UIView *owner, BOOL overColored) {
    if (!sh || !owner) return;
    BOOL inVisibleStockTabBar = isInsideVisibleStockTabBar(owner);
    // For stock TabBar Lottie icons, pre-color even while hidden so swapping hidden->visible has zero white flash.
    if (sh.hidden && !inVisibleStockTabBar) return;
    CGSize sz = shapeLayerEffectiveSize(sh, owner);
    BOOL isBgShape = isEncoreBackgroundShapeLayer(sh);
    BOOL isPillButtonHost = isPillButtonHostView(owner);
    BOOL isSmallIcon = isSmallIconShapeLayer(sh, owner, sz);

    if (isSmallIcon) {
        if (overColored) {
            restoreShapeLayer(sh);
            return;
        }
        if (sh.fillColor) {
            UIColor *liveFill = [UIColor colorWithCGColor:sh.fillColor];
            UIColor *base = objc_getAssociatedObject(sh, &kOrigShapeFillKey) ?: liveFill;
            // If Spotify actively changed the live color to another unmapped light shade (e.g. inactive #B3B3B3 -> active #FFFFFF), use live!
            if (mapLightTextToDarkForView(liveFill, owner) != nil) {
                base = liveFill;
                objc_setAssociatedObject(sh, &kOrigShapeFillKey, base, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            }
            UIColor *mapped = mapLightTextToDarkForView(base, owner);
            if (mapped) {
                if (!objc_getAssociatedObject(sh, &kOrigShapeFillKey)) {
                    objc_setAssociatedObject(sh, &kOrigShapeFillKey, base, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                }
                if (!cgColorsNearlyEqual(sh.fillColor, mapped.CGColor)) {
                    [CATransaction begin];
                    [CATransaction setDisableActions:YES];
                    sh.fillColor = mapped.CGColor;
                    [CATransaction commit];
                }
            }
        }
        if (sh.strokeColor) {
            UIColor *liveStroke = [UIColor colorWithCGColor:sh.strokeColor];
            UIColor *base = objc_getAssociatedObject(sh, &kOrigShapeStrokeKey) ?: liveStroke;
            if (mapLightTextToDarkForView(liveStroke, owner) != nil) {
                base = liveStroke;
                objc_setAssociatedObject(sh, &kOrigShapeStrokeKey, base, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            }
            UIColor *mapped = mapLightTextToDarkForView(base, owner);
            if (mapped) {
                if (!objc_getAssociatedObject(sh, &kOrigShapeStrokeKey)) {
                    objc_setAssociatedObject(sh, &kOrigShapeStrokeKey, base, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                }
                if (!cgColorsNearlyEqual(sh.strokeColor, mapped.CGColor)) {
                    [CATransaction begin];
                    [CATransaction setDisableActions:YES];
                    sh.strokeColor = mapped.CGColor;
                    [CATransaction commit];
                }
            }
        }
        applyLightThemeToShapeLayerAnimations(sh, owner);
    } else if (isBgShape || isPillButtonHost || sz.width > 56.0 || sz.height > 56.0) {
        // Never recolor Browse category cards or controls inside dark/tinted promo cards!
        if (isInsideBrowseCategoryCard(owner) || isInsideDarkOrColoredPromoCard(owner)) {
            restoreShapeLayer(sh);
            return;
        }
        // Encore card / pill / button CAShapeLayer background fill (e.g. Settings quick cards & short-label Encore.Button.Primary like "退出"!)
        if (sh.fillColor) {
            if (isCGColorSpotifyGreen(sh.fillColor) || isCGColorTintedSurface(sh.fillColor)) {
                clearAssociatedObjectIfPresent(sh, &kOrigShapeFillKey);
            } else {
                UIColor *base = objc_getAssociatedObject(sh, &kOrigShapeFillKey) ?: [UIColor colorWithCGColor:sh.fillColor];
                if (!isSpotifyGreen(base) && !isTintedSurfaceColor(base)) {
                    UIColor *mapped = mapDarkBgToLightSized(base, owner, sz);
                    if (!mapped && isPillButtonHost && !overColored) {
                        CGFloat r = 0, g = 0, b = 0, a = 0;
                        if (isColorVisible(base, &r, &g, &b, &a) && a >= 0.85 && MIN(r, MIN(g, b)) >= 0.90) {
                            mapped = [UIColor colorWithRed:0.906 green:0.906 blue:0.929 alpha:a];
                        }
                    }
                    if (mapped) {
                        if (!objc_getAssociatedObject(sh, &kOrigShapeFillKey)) {
                            objc_setAssociatedObject(sh, &kOrigShapeFillKey, base, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                        }
                        sh.fillColor = mapped.CGColor;
                    }
                }
            }
        }
        if (!overColored && sh.strokeColor) {
            UIColor *base = objc_getAssociatedObject(sh, &kOrigShapeStrokeKey) ?: [UIColor colorWithCGColor:sh.strokeColor];
            UIColor *mapped = mapLightBorderToDark(base);
            if (mapped) {
                if (!objc_getAssociatedObject(sh, &kOrigShapeStrokeKey)) {
                    objc_setAssociatedObject(sh, &kOrigShapeStrokeKey, base, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                }
                sh.strokeColor = mapped.CGColor;
            }
        }
    }
}

// Checks whether a gradient layer's enclosing context (strictly excluding owner's own gradient layer!)
// should stay dark/colored so page header gradients & fade scrims never self-block their own light remapping.
static BOOL isGradientProtectedContext(UIView *owner) {
    if (!owner) return YES;
    if (isInsideBrowseCategoryCard(owner) || isOverFullBleedMediaCard(owner)) return YES;
    if (isInsideNowPlayingBar(owner)) {
        if (isInsideGlassNowPlayingBar(owner)) return NO;
        return isStockNowPlayingBarOnDarkSurface(owner);
    }
    return isInsideDarkOrColoredPromoCard(owner);
}

static void applyThemeToGradientLayer(CAGradientLayer *gl, UIView *owner) {
    if (!gl || !owner) return;
    if (EeveeIsLightThemeActive()) {
        BOOL protDark = NO;
        if (isInSkippedContext(owner, &protDark) || isGradientProtectedContext(owner)) {
            NSArray *origColors = objc_getAssociatedObject(gl, &kOrigGradColorsKey);
            if (origColors) {
                gl.colors = origColors;
                objc_setAssociatedObject(gl, &kOrigGradColorsKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            }
            return;
        }
        NSArray *origColors = objc_getAssociatedObject(gl, &kOrigGradColorsKey);
        if (!origColors && gl.colors.count > 0) {
            origColors = [gl.colors copy];
        }
        if (origColors.count == 0) return;

        NSArray *mapped = mappedLightGradientColors(origColors, gl, owner);
        if (mapped) {
            if (!objc_getAssociatedObject(gl, &kOrigGradColorsKey)) {
                objc_setAssociatedObject(gl, &kOrigGradColorsKey, origColors, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            }
            gl.colors = mapped;
        }
    } else {
        NSArray *origColors = objc_getAssociatedObject(gl, &kOrigGradColorsKey);
        if (origColors) {
            gl.colors = origColors;
            objc_setAssociatedObject(gl, &kOrigGradColorsKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
    }
}

static CGImageRef _Nullable createTintedCGImage(CGImageRef srcImg, UIColor *tintColor) CF_RETURNS_RETAINED {
    if (!srcImg || !tintColor) return NULL;
    size_t pw = CGImageGetWidth(srcImg);
    size_t ph = CGImageGetHeight(srcImg);
    if (pw < 2 || ph < 2 || pw > 256 || ph > 256) return NULL;
    initStaticCachesOnce();
    if (!sDeviceRGBSpace) return NULL;
    CGContextRef ctx = CGBitmapContextCreate(NULL, pw, ph, 8, 0, sDeviceRGBSpace, kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
    if (!ctx) return NULL;
    CGRect rect = CGRectMake(0, 0, (CGFloat)pw, (CGFloat)ph);
    CGContextClearRect(ctx, rect);
    CGContextDrawImage(ctx, rect, srcImg);
    CGContextSetBlendMode(ctx, kCGBlendModeSourceIn);
    CGContextSetFillColorWithColor(ctx, tintColor.CGColor);
    CGContextFillRect(ctx, rect);
    CGImageRef outImg = CGBitmapContextCreateImage(ctx);
    CGContextRelease(ctx);
    return outImg;
}

static BOOL isMonochromeLightCGImage(CGImageRef srcImg) {
    if (!srcImg) return NO;
    size_t pw = CGImageGetWidth(srcImg);
    size_t ph = CGImageGetHeight(srcImg);
    if (pw < 2 || ph < 2 || pw > 256 || ph > 256) return NO;
    initStaticCachesOnce();
    if (!sDeviceRGBSpace) return NO;
    const int dim = 8;
    uint8_t pixels[8 * 8 * 4];
    memset(pixels, 0, sizeof(pixels));
    CGContextRef ctx = CGBitmapContextCreate(pixels, dim, dim, 8, dim * 4, sDeviceRGBSpace, kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
    if (!ctx) return NO;
    CGContextDrawImage(ctx, CGRectMake(0, 0, dim, dim), srcImg);
    CGContextRelease(ctx);
    int opaque = 0;
    int lightMono = 0;
    for (int i = 0; i < dim * dim; i++) {
        uint8_t a = pixels[i * 4 + 3];
        if (a < 48) continue;
        opaque++;
        int ur = MIN(255, (int)pixels[i * 4 + 0] * 255 / (int)a);
        int ug = MIN(255, (int)pixels[i * 4 + 1] * 255 / (int)a);
        int ub = MIN(255, (int)pixels[i * 4 + 2] * 255 / (int)a);
        int maxC = MAX(ur, MAX(ug, ub));
        int minC = MIN(ur, MIN(ug, ub));
        int luma = (299 * ur + 587 * ug + 114 * ub) / 1000;
        if (luma >= 135 && (maxC - minC) <= 36) lightMono++;
    }
    return (opaque >= 1 && ((float)lightMono / (float)opaque) >= 0.80f);
}

static char kLastTintedIconInfoKey;

static UIColor * _Nullable encoreIconCurrentEffectiveColor(UIView *v) {
    if (!gEncoreIconCls || ![v isKindOfClass:gEncoreIconCls]) return nil;
    initStaticCachesOnce();
    BOOL isAct = [v respondsToSelector:sSelIsActive] ? ((BOOL (*)(id, SEL))objc_msgSend)(v, sSelIsActive) : NO;
    UIColor *fg = [v respondsToSelector:sSelForegroundColor] ? ((UIColor *(*)(id, SEL))objc_msgSend)(v, sSelForegroundColor) : nil;
    UIColor *act = [v respondsToSelector:sSelActiveForegroundColor] ? ((UIColor *(*)(id, SEL))objc_msgSend)(v, sSelActiveForegroundColor) : nil;
    return isAct ? (act ?: fg) : (fg ?: act);
}

static UIColor * _Nullable encoreIconEffectiveMappedDarkColor(UIView *v) {
    UIColor *effective = encoreIconCurrentEffectiveColor(v);
    if (!effective || isSpotifyGreen(effective) || isHighSaturationColor(effective)) return nil;
    return mapLightTextToDarkForView(effective, v);
}

static void restoreEncoreIconColors(UIView *v) {
    if (!gEncoreIconCls || ![v isKindOfClass:gEncoreIconCls] || isObjectPinned(v)) return;
    initStaticCachesOnce();
    UIColor *origFg = objc_getAssociatedObject(v, &kOrigIconFgKey);
    if (origFg && [v respondsToSelector:sSelSetForegroundColor]) {
        ((void (*)(id, SEL, UIColor *))objc_msgSend)(v, sSelSetForegroundColor, origFg);
        objc_setAssociatedObject(v, &kOrigIconFgKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    UIColor *origAct = objc_getAssociatedObject(v, &kOrigIconActiveFgKey);
    if (origAct && [v respondsToSelector:sSelSetActiveForegroundColor]) {
        ((void (*)(id, SEL, UIColor *))objc_msgSend)(v, sSelSetActiveForegroundColor, origAct);
        objc_setAssociatedObject(v, &kOrigIconActiveFgKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    id origContents = objc_getAssociatedObject(v.layer, &kOrigLayerContentsKey);
    if (origContents) {
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        v.layer.contents = origContents;
        [CATransaction commit];
        objc_setAssociatedObject(v.layer, &kOrigLayerContentsKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        objc_setAssociatedObject(v.layer, &kLastTintedIconInfoKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
}

static void syncKeyboardAppearanceOnInputView(UIView *v, BOOL lightMode) {
    if (!v || isInsideOwnView(v)) return;
    UIKeyboardAppearance target = lightMode ? UIKeyboardAppearanceLight : UIKeyboardAppearanceDark;
    if ([v isKindOfClass:UITextField.class]) {
        UITextField *tf = (UITextField *)v;
        objc_setAssociatedObject(tf, &kOrigKeyboardAppearanceKey, @(target), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        tf.keyboardAppearance = target;
        if (tf.isFirstResponder) [tf reloadInputViews];
    } else if ([v isKindOfClass:UITextView.class]) {
        UITextView *tv = (UITextView *)v;
        objc_setAssociatedObject(tv, &kOrigKeyboardAppearanceKey, @(target), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        tv.keyboardAppearance = target;
        if (tv.isFirstResponder) [tv reloadInputViews];
    } else if ([v isKindOfClass:UISearchBar.class]) {
        UISearchBar *sb = (UISearchBar *)v;
        objc_setAssociatedObject(sb, &kOrigKeyboardAppearanceKey, @(target), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        sb.keyboardAppearance = target;
        if (@available(iOS 13.0, *)) {
            syncKeyboardAppearanceOnInputView(sb.searchTextField, lightMode);
        }
    }
}

static void restoreForegroundOnView(UIView *v) {
    if (isObjectPinned(v)) return;
    if ([v isKindOfClass:UITextField.class] || [v isKindOfClass:UITextView.class] || [v isKindOfClass:UISearchBar.class]) {
        syncKeyboardAppearanceOnInputView(v, NO);
    }
    if ([v isKindOfClass:UILabel.class]) {
        UILabel *lbl = (UILabel *)v;
        // CRITICAL: Always restore font & textColor BEFORE attributedText!
        // Setting lbl.font or lbl.textColor after lbl.attributedText makes UIKit overwrite every
        // attribute run in attributedText (e.g. blowing 12/13pt mini player text up to UIKit's 17pt default).
        UIFont *origFont = objc_getAssociatedObject(lbl, &kOrigFontKey);
        if (origFont) {
            lbl.font = origFont;
            objc_setAssociatedObject(lbl, &kOrigFontKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        UIColor *origTC = objc_getAssociatedObject(lbl, &kOrigTextColorKey);
        if (origTC) {
            lbl.textColor = origTC;
            objc_setAssociatedObject(lbl, &kOrigTextColorKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        NSAttributedString *origAttr = objc_getAssociatedObject(lbl, &kOrigAttrTextKey);
        if (origAttr) {
            NSString *curStr = lbl.attributedText.string;
            if (!curStr || [curStr isEqualToString:origAttr.string]) {
                lbl.attributedText = origAttr;
            }
            objc_setAssociatedObject(lbl, &kOrigAttrTextKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
    }
    UIColor *origTint = objc_getAssociatedObject(v, &kOrigTintColorKey);
    if (origTint) {
        v.tintColor = origTint;
        objc_setAssociatedObject(v, &kOrigTintColorKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if ([v isKindOfClass:UIImageView.class]) {
        UIImage *origImg = objc_getAssociatedObject(v, &kOrigImageKey);
        if (origImg) {
            ((UIImageView *)v).image = origImg;
            objc_setAssociatedObject(v, &kOrigImageKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
    } else if ([v isKindOfClass:UIButton.class]) {
        UIButton *btn = (UIButton *)v;
        UIColor *origBTC = objc_getAssociatedObject(btn, &kOrigBtnTitleColorKey);
        if (origBTC) {
            [btn setTitleColor:origBTC forState:UIControlStateNormal];
            objc_setAssociatedObject(btn, &kOrigBtnTitleColorKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        NSAttributedString *origBAttr = objc_getAssociatedObject(btn, &kOrigBtnAttrTitleKey);
        if (origBAttr) {
            [btn setAttributedTitle:origBAttr forState:UIControlStateNormal];
            objc_setAssociatedObject(btn, &kOrigBtnAttrTitleKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        if (@available(iOS 15.0, *)) {
            UIButtonConfiguration *cfg = btn.configuration;
            UIColor *origCfgFg = objc_getAssociatedObject(btn, &kOrigBtnCfgFgKey);
            UIColor *origCfgBg = objc_getAssociatedObject(btn, &kOrigBtnCfgBgKey);
            UIColor *origCfgBgView = objc_getAssociatedObject(btn, &kOrigBtnCfgBgViewKey);
            UIImage *origCfgImg = objc_getAssociatedObject(btn, &kOrigBtnCfgImageKey);
            NSAttributedString *origCfgAttr = objc_getAssociatedObject(btn, &kOrigBtnCfgAttrTitleKey);
            if (cfg && (origCfgFg || origCfgBg || origCfgBgView || origCfgImg || origCfgAttr)) {
                UIButtonConfiguration *copyCfg = [cfg copy];
                if (origCfgFg) copyCfg.baseForegroundColor = origCfgFg;
                if (origCfgBg) copyCfg.baseBackgroundColor = origCfgBg;
                if (origCfgBgView) copyCfg.background.backgroundColor = origCfgBgView;
                if (origCfgImg) copyCfg.image = origCfgImg;
                if (origCfgAttr) copyCfg.attributedTitle = origCfgAttr;
                btn.configuration = copyCfg;
            }
            objc_setAssociatedObject(btn, &kOrigBtnCfgFgKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            objc_setAssociatedObject(btn, &kOrigBtnCfgBgKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            objc_setAssociatedObject(btn, &kOrigBtnCfgBgViewKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            objc_setAssociatedObject(btn, &kOrigBtnCfgImageKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            objc_setAssociatedObject(btn, &kOrigBtnCfgAttrTitleKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        UIImage *origImg = objc_getAssociatedObject(btn, &kOrigImageKey);
        if (origImg) {
            [btn setImage:origImg forState:UIControlStateNormal];
            objc_setAssociatedObject(btn, &kOrigImageKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        UIImage *origSelImg = objc_getAssociatedObject(btn, &kOrigBtnImgSelectedKey);
        if (origSelImg) {
            [btn setImage:origSelImg forState:UIControlStateSelected];
            objc_setAssociatedObject(btn, &kOrigBtnImgSelectedKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        UIImage *origHiImg = objc_getAssociatedObject(btn, &kOrigBtnImgHighlightedKey);
        if (origHiImg) {
            [btn setImage:origHiImg forState:UIControlStateHighlighted];
            objc_setAssociatedObject(btn, &kOrigBtnImgHighlightedKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
    } else if ([v isKindOfClass:UITextField.class]) {
        UITextField *tf = (UITextField *)v;
        UIColor *origTC = objc_getAssociatedObject(tf, &kOrigTextColorKey);
        if (origTC) {
            tf.textColor = origTC;
            objc_setAssociatedObject(tf, &kOrigTextColorKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        NSDictionary *origDef = objc_getAssociatedObject(tf, &kOrigDefaultTextAttrsKey);
        if (origDef) {
            tf.defaultTextAttributes = origDef;
            objc_setAssociatedObject(tf, &kOrigDefaultTextAttrsKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        NSDictionary *origTyp = objc_getAssociatedObject(tf, &kOrigTypingAttrsKey);
        if (origTyp) {
            tf.typingAttributes = origTyp;
            objc_setAssociatedObject(tf, &kOrigTypingAttrsKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        if (origTC && !tf.markedTextRange && tf.attributedText.length > 0) {
            NSMutableAttributedString *mut = [tf.attributedText mutableCopy];
            [mut addAttribute:NSForegroundColorAttributeName value:origTC range:NSMakeRange(0, mut.length)];
            UITextRange *sel = tf.selectedTextRange;
            tf.attributedText = mut;
            if (sel) tf.selectedTextRange = sel;
        }
        NSAttributedString *origPH = objc_getAssociatedObject(tf, &kOrigAttrTextKey);
        if (origPH) {
            tf.attributedPlaceholder = origPH;
            objc_setAssociatedObject(tf, &kOrigAttrTextKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
    } else if ([v isKindOfClass:UITextView.class]) {
        UITextView *tv = (UITextView *)v;
        UIColor *origTC = objc_getAssociatedObject(tv, &kOrigTextColorKey);
        if (origTC) {
            tv.textColor = origTC;
            objc_setAssociatedObject(tv, &kOrigTextColorKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        NSDictionary *origTyp = objc_getAssociatedObject(tv, &kOrigTypingAttrsKey);
        if (origTyp) {
            tv.typingAttributes = origTyp;
            objc_setAssociatedObject(tv, &kOrigTypingAttrsKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        NSAttributedString *origAttr = objc_getAssociatedObject(tv, &kOrigAttrTextKey);
        if (origAttr) {
            tv.attributedText = origAttr;
            objc_setAssociatedObject(tv, &kOrigAttrTextKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        } else if (origTC && !tv.markedTextRange && tv.attributedText.length > 0) {
            NSMutableAttributedString *mut = [tv.attributedText mutableCopy];
            [mut addAttribute:NSForegroundColorAttributeName value:origTC range:NSMakeRange(0, mut.length)];
            NSRange sel = tv.selectedRange;
            tv.attributedText = mut;
            if (sel.location != NSNotFound && sel.location + sel.length <= tv.attributedText.length) {
                tv.selectedRange = sel;
            }
        }
    }
    restoreEncoreIconColors(v);
}

static void applyThemeToNavigationBar(UINavigationBar *nb) {
    if (!nb || isInsideOwnView(nb)) return;
    UIUserInterfaceStyle target = EeveeTargetInterfaceStyle();
    if (@available(iOS 13.0, *)) {
        if (nb.overrideUserInterfaceStyle != target) {
            nb.overrideUserInterfaceStyle = target;
        }
    }

    BOOL useLightBar = (target == UIUserInterfaceStyleLight);
    if (useLightBar) {
        UIColor *darkInk = [UIColor colorWithWhite:0.06 alpha:1.0];
        if (!objc_getAssociatedObject(nb, &kOrigTintColorKey) && nb.tintColor) {
            objc_setAssociatedObject(nb, &kOrigTintColorKey, nb.tintColor, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        if (![nb.tintColor isEqual:darkInk]) nb.tintColor = darkInk;
        for (UINavigationItem *item in nb.items) {
            if (item.backBarButtonItem && ![item.backBarButtonItem.tintColor isEqual:darkInk]) item.backBarButtonItem.tintColor = darkInk;
            for (UIBarButtonItem *bi in item.leftBarButtonItems) {
                if (![bi.tintColor isEqual:darkInk]) bi.tintColor = darkInk;
            }
            for (UIBarButtonItem *bi in item.rightBarButtonItems) {
                if (![bi.tintColor isEqual:darkInk]) bi.tintColor = darkInk;
            }
        }
    } else {
        UIColor *origTint = objc_getAssociatedObject(nb, &kOrigTintColorKey);
        UIColor *restoreColor = origTint ?: UIColor.whiteColor;
        if (origTint) {
            objc_setAssociatedObject(nb, &kOrigTintColorKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        if (![nb.tintColor isEqual:restoreColor]) nb.tintColor = restoreColor;
        for (UINavigationItem *item in nb.items) {
            if (item.backBarButtonItem && ![item.backBarButtonItem.tintColor isEqual:UIColor.whiteColor]) item.backBarButtonItem.tintColor = UIColor.whiteColor;
            for (UIBarButtonItem *bi in item.leftBarButtonItems) {
                if (![bi.tintColor isEqual:UIColor.whiteColor]) bi.tintColor = UIColor.whiteColor;
            }
            for (UIBarButtonItem *bi in item.rightBarButtonItems) {
                if (![bi.tintColor isEqual:UIColor.whiteColor]) bi.tintColor = UIColor.whiteColor;
            }
        }
    }
}

static BOOL isSystemGlassSheetContainerView(UIView *v) {
    if (!v) return NO;
    return (getClassFlags(v.class) & EeveeClsFlagSystemGlassSheet) != 0;
}

static BOOL isSheetOrModalContainerView(UIView *v) {
    if (!v) return NO;
    return (getClassFlags(v.class) & EeveeClsFlagSheetOrModal) != 0;
}

static BOOL isFullScreenModalHost(UIView *host) {
    if (!host) return NO;
    UIView *probes[3] = { host, host.subviews.firstObject, host.subviews.firstObject.subviews.firstObject };
    for (int i = 0; i < 3; i++) {
        UIView *p = probes[i];
        if (!p) continue;
        if ([p.nextResponder isKindOfClass:UIViewController.class]) {
            UIViewController *vc = (UIViewController *)p.nextResponder;
            UIModalPresentationStyle mps = vc.modalPresentationStyle;
            if (mps == UIModalPresentationFullScreen || mps == UIModalPresentationOverFullScreen) {
                return YES;
            }
            if (vc.presentationController && (getClassFlags(vc.presentationController.class) & EeveeClsFlagFullscreen)) {
                return YES;
            }
        }
    }
    CGSize hostSz = host.bounds.size;
    if (hostSz.height <= 1.0 || hostSz.width <= 1.0) {
        return YES;
    }
    UIWindow *win = host.window;
    if (win) {
        CGSize winSz = win.bounds.size;
        if (winSz.width > 200.0 && winSz.height > 200.0 &&
            hostSz.height >= winSz.height - 16.0 && hostSz.width >= winSz.width - 8.0) {
            return YES;
        }
    }
    return NO;
}

static UIView * _Nullable enclosingSheetContainer(UIView *v) {
    UIView *cur = v;
    UIView *fallback = nil;
    for (int depth = 0; cur && depth < 18; depth++) {
        uint64_t cf = getClassFlags(cur.class);
        if (cf & EeveeClsFlagSystemGlassSheet) {
            if (!isFullScreenModalHost(cur)) {
                // Prefer outermost non-fullscreen UIDropShadowView when present (e.g. above _UIDropShadowClippingView)
                fallback = cur;
                const char *cn = class_getName(cur.class);
                if (cn && (strstr(cn, "UIDropShadowView") != NULL || strstr(cn, "_UIPopoverView") != NULL)) {
                    return cur;
                }
            }
        } else if (!fallback && (cf & EeveeClsFlagSheetOrModal)) {
            if (!isFullScreenModalHost(cur)) {
                fallback = cur;
            }
        }
        if ([cur isKindOfClass:UIWindow.class]) break;
        cur = cur.superview;
    }
    return fallback;
}

static BOOL isInsideSheetContainer(UIView *v) {
    if (!v) return NO;
    uint64_t cached = getFrameTopoFlags(v);
    if (cached & EeveeTopoSheetKnown) {
        return (cached & EeveeTopoSheetYes) != 0;
    }
    BOOL res = (enclosingSheetContainer(v) != nil);
    setFrameTopoFlags(v, EeveeTopoSheetKnown | (res ? EeveeTopoSheetYes : 0));
    return res;
}

static BOOL subtreeContainsProtectedDarkView(UIView *root);

static BOOL sheetHostHasGlassBackdrop(UIView *sheetHost) {
    if (!sheetHost || isFullScreenModalHost(sheetHost)) return NO;
    if (isSystemGlassSheetContainerView(sheetHost)) return YES;
    CGFloat minBackW = MAX(180.0, sheetHost.bounds.size.width * 0.70);
    __block BOOL foundVE = NO;
    __block int checked = 0;
    forEachView(sheetHost, ^(UIView *sub, BOOL *stop) {
        if (++checked > 28) {
            *stop = YES;
            return;
        }
        if ([sub isKindOfClass:UIVisualEffectView.class] &&
            sub.bounds.size.width >= minBackW &&
            sub.bounds.size.height >= 120.0) {
            foundVE = YES;
            *stop = YES;
        }
    });
    return foundVE;
}

static BOOL isSheetBackdropCanvas(UIView * _Nullable view, CGSize sz) {
    if (!view) return NO;
    if ([view isKindOfClass:UIControl.class] ||
        [view isKindOfClass:UIImageView.class] ||
        [view isKindOfClass:UITextField.class] ||
        [view isKindOfClass:UISearchBar.class] ||
        [view isKindOfClass:UILabel.class]) {
        return NO;
    }
    if (sz.width <= 1.0 || sz.height <= 1.0) sz = view.bounds.size;
    if (sz.height <= 12.0 || sz.width < 120.0) return NO;
    if (looksLikeCardOrPillSurface(view, sz)) return NO;

    UIView *sheetHost = enclosingSheetContainer(view);
    if (!sheetHost || !sheetHostHasGlassBackdrop(sheetHost)) return NO;
    if (subtreeContainsProtectedDarkView(sheetHost)) return NO;

    CGFloat sheetW = sheetHost.bounds.size.width;
    if (sheetW <= 1.0) {
        UIWindow *win = view.window;
        sheetW = win ? win.bounds.size.width : 400.0;
    }
    // Preserve inset rounded cards inside a sheet; only clear full-width sheet canvases & list rows
    if (view.layer.cornerRadius >= 6.0 && sz.width < sheetW * 0.94) return NO;

    if (([view isKindOfClass:UITableView.class] ||
         [view isKindOfClass:UICollectionView.class] ||
         [view isKindOfClass:UITableViewCell.class] ||
         [view isKindOfClass:UICollectionViewCell.class]) &&
        sz.width >= sheetW * 0.82 && sz.height >= 36.0) {
        return YES;
    }
    if (view.superview &&
        ([view.superview isKindOfClass:UITableViewCell.class] ||
         [view.superview isKindOfClass:UICollectionViewCell.class]) &&
        sz.width >= sheetW * 0.85 && sz.height >= 36.0 && view.layer.cornerRadius < 6.0) {
        return YES;
    }
    if (sz.width >= sheetW * 0.88 && sz.height >= 64.0) {
        return YES;
    }
    return NO;
}

static BOOL subtreeContainsProtectedDarkView(UIView *root) {
    if (!root) return NO;
    __block BOOL found = NO;
    __block int checked = 0;
    forEachView(root, ^(UIView *sub, BOOL *stop) {
        if (++checked > 72) {
            *stop = YES;
            return;
        }
        uint64_t cf = getClassFlags(sub.class);
        if (!(cf & EeveeClsFlagNowPlayingBar) && (cf & EeveeClsFlagProtectedDark)) {
            found = YES;
            *stop = YES;
            return;
        }
        if ([sub.nextResponder isKindOfClass:UIViewController.class]) {
            if (isProtectedDarkVC((UIViewController *)sub.nextResponder)) {
                found = YES;
                *stop = YES;
            }
        }
    });
    return found;
}

typedef struct CAColorMatrix {
    float m11, m12, m13, m14, m15;
    float m21, m22, m23, m24, m25;
    float m31, m32, m33, m34, m35;
    float m41, m42, m43, m44, m45;
} EeveeCAColorMatrix;

static BOOL isSwiftUIDarkHardcodedSheetHost(UIView *v) {
    if (!v) return NO;
    return (getClassFlags(v.class) & EeveeClsFlagDevicePickerHost) != 0;
}

static BOOL hasInvertFilterInAncestors(UIView *v) {
    for (UIView *cur = v.superview; cur; cur = cur.superview) {
        if (objc_getAssociatedObject(cur, &kAppliedInvertFilterKey) != nil) return YES;
        if ([cur isKindOfClass:UIWindow.class]) break;
    }
    return NO;
}

static id _Nullable createLightHuePreservingInvertFilter(void) {
    initStaticCachesOnce();
    if (!sCAFilterCls || ![sCAFilterCls respondsToSelector:sSelFilterWithType]) return nil;
    id f = ((id (*)(id, SEL, NSString *))objc_msgSend)(sCAFilterCls, sSelFilterWithType, @"colorMatrix");
    if (!f) return nil;
    EeveeCAColorMatrix mat = {
        +0.574f, -1.430f, -0.144f, +1.000f, 0.0f,
        -0.426f, -0.430f, -0.144f, +1.000f, 0.0f,
        -0.426f, -1.430f, +0.856f, +1.000f, 0.0f,
         0.000f,  0.000f,  0.000f, +1.000f, 0.0f
    };
    NSValue *val = nil;
    if ([NSValue respondsToSelector:sSelValueWithCAColorMatrix]) {
        val = ((NSValue *(*)(id, SEL, EeveeCAColorMatrix))objc_msgSend)(NSValue.class, sSelValueWithCAColorMatrix, mat);
    } else {
        val = [NSValue valueWithBytes:&mat objCType:@encode(struct CAColorMatrix)];
    }
    if (!val) return nil;
    [f setValue:val forKey:@"inputColorMatrix"];
    [f setValue:@"eeveeLightInvert" forKey:@"name"];
    return f;
}

static void restoreInvertFilterOnView(UIView *v) {
    if (!v) return;
    if (objc_getAssociatedObject(v, &kAppliedInvertFilterKey) != nil) {
        v.layer.filters = nil;
        objc_setAssociatedObject(v, &kAppliedInvertFilterKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
}

static void applyLightInvertFilterIfNeeded(UIView *v) {
    if (!v || !isSwiftUIDarkHardcodedSheetHost(v)) return;
    if (hasInvertFilterInAncestors(v)) return;
    if (objc_getAssociatedObject(v, &kAppliedInvertFilterKey) != nil && v.layer.filters.count > 0) return;
    id f = createLightHuePreservingInvertFilter();
    if (f) {
        v.layer.filters = @[f];
        objc_setAssociatedObject(v, &kAppliedInvertFilterKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
}

static BOOL isInvertPageHostView(UIView * _Nullable v) {
    return v && (getClassFlags(v.class) & EeveeClsFlagInvertPageHost) != 0;
}

// Cover art / thumbnails inside an inverted SwiftUI page must keep their original colors: the filter is an
// involution (applying it twice is identity), so cover-sized SwiftUI image layers carry the same filter and
// end up un-inverted once the hosting view's filter is applied on top of them.
static char kCoverCounterInvertKey;

static void syncInvertPageCoverCounterFilters(UIView *host, BOOL enable) {
    if (!host) return;
    NSMutableArray<CALayer *> *stack = [NSMutableArray arrayWithObject:host.layer];
    int visited = 0;
    while (stack.count > 0 && visited < 400) {
        CALayer *l = stack.lastObject;
        [stack removeLastObject];
        visited++;
        const char *cn = class_getName(object_getClass(l));
        BOOL isImageLayer = (cn && strstr(cn, "ImageLayer") != NULL);
        if (isImageLayer) {
            CGSize sz = l.bounds.size;
            BOOL isCover = (sz.width >= 40.0 && sz.height >= 40.0 && sz.width <= 140.0 && sz.height <= 140.0 &&
                            l.contents != nil);
            BOOL marked = objc_getAssociatedObject(l, &kCoverCounterInvertKey) != nil;
            if (enable && isCover) {
                if (!marked || l.filters.count == 0) {
                    id f = createLightHuePreservingInvertFilter();
                    if (f) {
                        [CATransaction begin];
                        [CATransaction setDisableActions:YES];
                        l.filters = @[f];
                        [CATransaction commit];
                        objc_setAssociatedObject(l, &kCoverCounterInvertKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                    }
                }
            } else if ((!enable || !isCover) && marked) {
                [CATransaction begin];
                [CATransaction setDisableActions:YES];
                l.filters = nil;
                [CATransaction commit];
                objc_setAssociatedObject(l, &kCoverCounterInvertKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            }
            continue;
        }
        for (CALayer *child in l.sublayers) {
            [stack addObject:child];
        }
    }
}

static void applyInvertPageHostTheme(UIView *host) {
    if (!host) return;
    if (objc_getAssociatedObject(host, &kAppliedInvertFilterKey) == nil || host.layer.filters.count == 0) {
        id f = createLightHuePreservingInvertFilter();
        if (f) {
            host.layer.filters = @[f];
            objc_setAssociatedObject(host, &kAppliedInvertFilterKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
    }
    // Undo any earlier per-view color remapping so the filter inverts the original dark palette exactly once.
    UIColor *origBg = objc_getAssociatedObject(host, &kOrigBgColorKey);
    if (origBg) {
        host.backgroundColor = origBg;
        objc_setAssociatedObject(host, &kOrigBgColorKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    UIColor *origLBg = objc_getAssociatedObject(host.layer, &kOrigLayerBgKey);
    if (origLBg) {
        host.layer.backgroundColor = origLBg.CGColor;
        objc_setAssociatedObject(host.layer, &kOrigLayerBgKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    syncInvertPageCoverCounterFilters(host, YES);
    __weak UIView *weakHost = host;
    NSArray<NSNumber *> *delays = @[@0.25, @0.9, @2.0];
    for (NSNumber *d in delays) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(d.doubleValue * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            UIView *h = weakHost;
            if (!h || !h.window || !EeveeIsLightThemeActive()) return;
            syncInvertPageCoverCounterFilters(h, YES);
        });
    }
}

static void restoreInvertPageHostTheme(UIView *host) {
    if (!host) return;
    syncInvertPageCoverCounterFilters(host, NO);
    restoreInvertFilterOnView(host);
}

static BOOL isGlassVisualEffect(UIVisualEffect * _Nullable eff) {
    if (!eff) return NO;
    const char *cn = class_getName(eff.class);
    return cn && strstr(cn, "GlassEffect") != NULL;
}

static BOOL viewOrLayerHasAccentFill(UIView * _Nullable u) {
    if (!u || u.hidden || u.alpha < 0.05) return NO;
    if (isSpotifyGreen(u.backgroundColor) || isTintedSurfaceColor(u.backgroundColor)) return YES;
    if (u.layer.backgroundColor &&
        (isCGColorSpotifyGreen(u.layer.backgroundColor) || isCGColorTintedSurface(u.layer.backgroundColor))) {
        return YES;
    }
    if ([u.layer isKindOfClass:CAShapeLayer.class]) {
        CGColorRef fc = ((CAShapeLayer *)u.layer).fillColor;
        if (fc && (isCGColorSpotifyGreen(fc) || isCGColorTintedSurface(fc))) return YES;
    }
    for (CALayer *sl in u.layer.sublayers) {
        if (sl.hidden || sl.opacity < 0.1 || [sl.delegate isKindOfClass:UIView.class]) continue;
        if ([sl isKindOfClass:CAShapeLayer.class]) {
            CGColorRef fc = ((CAShapeLayer *)sl).fillColor;
            if (fc && (isCGColorSpotifyGreen(fc) || isCGColorTintedSurface(fc))) return YES;
        } else if (sl.backgroundColor &&
                   (isCGColorSpotifyGreen(sl.backgroundColor) || isCGColorTintedSurface(sl.backgroundColor))) {
            return YES;
        }
    }
    if (@available(iOS 15.0, *)) {
        if ([u isKindOfClass:UIButton.class]) {
            UIButtonConfiguration *cfg = ((UIButton *)u).configuration;
            if (cfg) {
                if (isSpotifyGreen(cfg.baseBackgroundColor) || isTintedSurfaceColor(cfg.baseBackgroundColor) ||
                    isSpotifyGreen(cfg.background.backgroundColor) || isTintedSurfaceColor(cfg.background.backgroundColor)) {
                    return YES;
                }
            }
        }
    }
    return NO;
}

static BOOL chipHostHasAccentFill(UIView *ve) {
    if (!ve) return NO;
    if ([ve isKindOfClass:UIVisualEffectView.class]) {
        UIView *cv = ((UIVisualEffectView *)ve).contentView;
        if (viewOrLayerHasAccentFill(cv)) return YES;
        for (UIView *sub in cv.subviews) {
            if (viewOrLayerHasAccentFill(sub)) return YES;
        }
    }
    CGSize veSz = ve.bounds.size;
    UIView *cur = ve;
    for (int d = 0; cur && d < 4; d++) {
        if (viewOrLayerHasAccentFill(cur)) return YES;
        CGSize csz = cur.bounds.size;
        if (d > 0 && csz.height > 0.0 && csz.height <= 64.0 && csz.width <= 280.0) {
            for (UIView *sib in cur.subviews) {
                if (sib == ve || isInsideOwnView(sib) || sib.hidden || sib.alpha < 0.1) continue;
                CGSize ssz = sib.bounds.size;
                if (veSz.width > 1.0 && (ssz.width < veSz.width * 0.70 || ssz.height < veSz.height * 0.70)) continue;
                if (viewOrLayerHasAccentFill(sib)) return YES;
            }
        }
        if ([cur isKindOfClass:UICollectionViewCell.class] || [cur isKindOfClass:UITableViewCell.class] ||
            [cur isKindOfClass:UIScrollView.class] || [cur isKindOfClass:UIWindow.class]) {
            break;
        }
        cur = cur.superview;
    }
    return NO;
}

static inline BOOL hasToolbarChipOverride(UIVisualEffectView *ve) {
    if (!ve) return NO;
    return (objc_getAssociatedObject(ve, &kOrigVisualEffectKey) != nil ||
            objc_getAssociatedObject(ve, &kOrigVEContentBgKey) != nil);
}

static void clearToolbarChipDecorationKeepingEffect(UIVisualEffectView *ve) {
    if (!ve) return;
    initStaticCachesOnce();
    clearAssociatedObjectIfPresent(ve, &kOrigVisualEffectKey);
    id origCorner = objc_getAssociatedObject(ve, &kOrigCornerConfigKey);
    if (origCorner) {
        if ([ve respondsToSelector:sSelSetCornerConfiguration]) {
            ((void (*)(id, SEL, id))objc_msgSend)(ve, sSelSetCornerConfiguration, origCorner == NSNull.null ? nil : origCorner);
        }
        if ([ve.contentView respondsToSelector:sSelSetCornerConfiguration]) {
            ((void (*)(id, SEL, id))objc_msgSend)(ve.contentView, sSelSetCornerConfiguration, origCorner == NSNull.null ? nil : origCorner);
        }
        objc_setAssociatedObject(ve, &kOrigCornerConfigKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    id origContentBg = objc_getAssociatedObject(ve, &kOrigVEContentBgKey);
    if (origContentBg) {
        ve.contentView.backgroundColor = (origContentBg == NSNull.null) ? nil : (UIColor *)origContentBg;
        objc_setAssociatedObject(ve, &kOrigVEContentBgKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if (@available(iOS 13.0, *)) {
        NSNumber *origStyleNum = objc_getAssociatedObject(ve, &kOrigOverrideStyleKey);
        if (origStyleNum) {
            ve.overrideUserInterfaceStyle = (UIUserInterfaceStyle)origStyleNum.integerValue;
            if (@available(iOS 17.0, *)) {
                [ve.traitOverrides removeTrait:UITraitUserInterfaceStyle.class];
            }
            objc_setAssociatedObject(ve, &kOrigOverrideStyleKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
    }
}

static BOOL isToolbarChipVisualEffectView(UIVisualEffectView *ve) {
    if (!ve || isInsideOwnView(ve)) return NO;
    if (isInsideNowPlayingBar(ve) || isInsideVisibleStockTabBar(ve) ||
        isInsideHiddenStockTabBar(ve) || isInsideSheetContainer(ve)) {
        return NO;
    }
    if (chipHostHasAccentFill(ve)) return NO;
    UIView *cur = ve.superview;
    for (int d = 0; cur && d < 6; d++) {
        if (getClassFlags(cur.class) & EeveeClsFlagToolbarChip) {
            return !isOverColoredOrPhotoSurface(ve);
        }
        NSString *aid = cur.accessibilityIdentifier;
        if (aid && [aid hasPrefix:@"PlaylistCuration."]) {
            return !isOverColoredOrPhotoSurface(ve);
        }
        cur = cur.superview;
    }
    // Generic fallback for any dark-blur filter/category pill chip sitting on a Light page
    if ([ve.effect isKindOfClass:UIBlurEffect.class] && !isGlassVisualEffect(ve.effect)) {
        CGSize sz = ve.bounds.size;
        if (sz.width >= 36.0 && sz.width <= 240.0 && sz.height >= 24.0 && sz.height <= 46.0 &&
            !isOverColoredOrPhotoSurface(ve)) {
            BOOL capsule = (ve.layer.cornerRadius >= sz.height * 0.35) ||
                           (ve.superview && ve.superview.layer.cornerRadius >= sz.height * 0.35);
            if (capsule && (viewContainsLabel(ve) || (ve.superview && viewContainsLabel(ve.superview)))) {
                return YES;
            }
        }
    }
    return NO;
}

static UIVisualEffect *createLightToolbarChipEffect(BOOL *outIsGlass) {
    initStaticCachesOnce();
    BOOL glassActive = atomic_load_explicit(&gLiquidGlassTabBarActive, memory_order_relaxed) ||
                       atomic_load_explicit(&gLiquidGlassNowPlayingBarActive, memory_order_relaxed);
    if (glassActive && sUIGlassEffectCls && [sUIGlassEffectCls respondsToSelector:sSelEffectWithStyle]) {
        UIVisualEffect *glass = ((UIVisualEffect *(*)(id, SEL, NSInteger))objc_msgSend)(sUIGlassEffectCls, sSelEffectWithStyle, 0);
        if (glass) {
            if (outIsGlass) *outIsGlass = YES;
            return glass;
        }
    }
    if (outIsGlass) *outIsGlass = NO;
    if (@available(iOS 13.0, *)) {
        return [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemUltraThinMaterialLight];
    }
    return [UIBlurEffect effectWithStyle:UIBlurEffectStyleExtraLight];
}

static void applyLightToolbarChipEffectOnView(UIVisualEffectView *ve, UIVisualEffect * _Nullable origEffectHint) {
    if (!ve || !isToolbarChipVisualEffectView(ve)) return;
    initStaticCachesOnce();
    UIVisualEffect *curEff = origEffectHint ?: ve.effect;
    if (!objc_getAssociatedObject(ve, &kOrigVisualEffectKey) && curEff && !isGlassVisualEffect(curEff)) {
        objc_setAssociatedObject(ve, &kOrigVisualEffectKey, curEff, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }

    if (@available(iOS 13.0, *)) {
        if (ve.overrideUserInterfaceStyle != UIUserInterfaceStyleLight) {
            if (!objc_getAssociatedObject(ve, &kOrigOverrideStyleKey)) {
                objc_setAssociatedObject(ve, &kOrigOverrideStyleKey, @(ve.overrideUserInterfaceStyle), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            }
            ve.overrideUserInterfaceStyle = UIUserInterfaceStyleLight;
            if (@available(iOS 17.0, *)) {
                ve.traitOverrides.userInterfaceStyle = UIUserInterfaceStyleLight;
            }
        }
    }

    BOOL isGlass = NO;
    UIVisualEffect *targetEff = createLightToolbarChipEffect(&isGlass);
    if (isGlass) {
        if (!isGlassVisualEffect(ve.effect)) {
            ve.effect = targetEff;
        }
        if (sUICornerConfigCls && [sUICornerConfigCls respondsToSelector:sSelCapsuleConfiguration] &&
            [ve respondsToSelector:sSelCornerConfiguration] && [ve respondsToSelector:sSelSetCornerConfiguration]) {
            if (!objc_getAssociatedObject(ve, &kOrigCornerConfigKey)) {
                id origCorner = ((id (*)(id, SEL))objc_msgSend)(ve, sSelCornerConfiguration);
                objc_setAssociatedObject(ve, &kOrigCornerConfigKey, origCorner ?: NSNull.null, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            }
            id capCfg = ((id (*)(id, SEL))objc_msgSend)(sUICornerConfigCls, sSelCapsuleConfiguration);
            if (capCfg) {
                ((void (*)(id, SEL, id))objc_msgSend)(ve, sSelSetCornerConfiguration, capCfg);
                if ([ve.contentView respondsToSelector:sSelSetCornerConfiguration]) {
                    ((void (*)(id, SEL, id))objc_msgSend)(ve.contentView, sSelSetCornerConfiguration, capCfg);
                }
            }
        }
        // Subtle Apple light-gray glass fill matching Liked Songs filter chips (e.g. mood/genre pills)
        // so playlist toolbar chips (e.g. Duplicate / Sort / Select) stand out cleanly on pure white backgrounds.
        if (!objc_getAssociatedObject(ve, &kOrigVEContentBgKey)) {
            objc_setAssociatedObject(ve, &kOrigVEContentBgKey, ve.contentView.backgroundColor ?: NSNull.null, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        ve.contentView.clipsToBounds = YES;
        ve.contentView.backgroundColor = [UIColor colorWithRed:0.0 green:0.0 blue:0.03 alpha:0.075];
    } else {
        ve.effect = targetEff;
        if (!objc_getAssociatedObject(ve, &kOrigVEContentBgKey)) {
            objc_setAssociatedObject(ve, &kOrigVEContentBgKey, ve.contentView.backgroundColor ?: NSNull.null, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        ve.contentView.backgroundColor = [UIColor colorWithRed:0.918 green:0.918 blue:0.938 alpha:0.94];
    }
}

static void restoreToolbarChipEffectOnView(UIVisualEffectView *ve) {
    if (!ve) return;
    initStaticCachesOnce();
    UIVisualEffect *origEff = objc_getAssociatedObject(ve, &kOrigVisualEffectKey);
    if (origEff) {
        ve.effect = origEff;
        objc_setAssociatedObject(ve, &kOrigVisualEffectKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    id origCorner = objc_getAssociatedObject(ve, &kOrigCornerConfigKey);
    if (origCorner) {
        if ([ve respondsToSelector:sSelSetCornerConfiguration]) {
            ((void (*)(id, SEL, id))objc_msgSend)(ve, sSelSetCornerConfiguration, origCorner == NSNull.null ? nil : origCorner);
        }
        if ([ve.contentView respondsToSelector:sSelSetCornerConfiguration]) {
            ((void (*)(id, SEL, id))objc_msgSend)(ve.contentView, sSelSetCornerConfiguration, origCorner == NSNull.null ? nil : origCorner);
        }
        objc_setAssociatedObject(ve, &kOrigCornerConfigKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    id origContentBg = objc_getAssociatedObject(ve, &kOrigVEContentBgKey);
    if (origContentBg) {
        ve.contentView.backgroundColor = (origContentBg == NSNull.null) ? nil : (UIColor *)origContentBg;
        objc_setAssociatedObject(ve, &kOrigVEContentBgKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
}

static void syncSheetAndVisualEffectStyle(UIView *v) {
    if (!v || isInsideOwnView(v)) return;
    if (@available(iOS 13.0, *)) {
        if (getClassFlags(v.class) & EeveeClsFlagUITabBarInternal) return;
        BOOL isSheet = isSheetOrModalContainerView(v);
        BOOL isVE = [v isKindOfClass:UIVisualEffectView.class];
        BOOL isSheetDarkOverride = (!isSheet && !isVE && v.overrideUserInterfaceStyle == UIUserInterfaceStyleDark && isInsideSheetContainer(v));
        if (!isSheet && !isVE && !isSheetDarkOverride) {
            if (!EeveeIsLightThemeActive() && objc_getAssociatedObject(v, &kOrigOverrideStyleKey) != nil) {
                // Fall through to restore previously overridden style on dark switch
            } else {
                return;
            }
        }

        if (!EeveeIsLightThemeActive()) {
            if (isVE) {
                restoreToolbarChipEffectOnView((UIVisualEffectView *)v);
            }
            NSNumber *orig = objc_getAssociatedObject(v, &kOrigOverrideStyleKey);
            if (orig) {
                UIUserInterfaceStyle origStyle = (UIUserInterfaceStyle)orig.integerValue;
                if (v.overrideUserInterfaceStyle != origStyle) {
                    v.overrideUserInterfaceStyle = origStyle;
                }
                if (@available(iOS 17.0, *)) {
                    [v.traitOverrides removeTrait:UITraitUserInterfaceStyle.class];
                }
                objc_setAssociatedObject(v, &kOrigOverrideStyleKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            }
            return;
        }

        BOOL protDark = NO;
        if (isInSkippedContext(v, &protDark) || (isSheet && subtreeContainsProtectedDarkView(v))) {
            return;
        }
        if (isVE) {
            UIVisualEffectView *ve = (UIVisualEffectView *)v;
            if (hasToolbarChipOverride(ve) && chipHostHasAccentFill(ve)) {
                restoreToolbarChipEffectOnView(ve);
                clearToolbarChipDecorationKeepingEffect(ve);
                return;
            }
            if (isToolbarChipVisualEffectView(ve)) {
                applyLightToolbarChipEffectOnView(ve, nil);
                return;
            }
        }
        // Spotify hardcodes overrideUserInterfaceStyle = .dark on UIDropShadowView, Sheet containers,
        // and inner UILayoutContainerView wrappers — flip them to Light so iOS 26 Liquid Glass sheets render bright!
        if (v.overrideUserInterfaceStyle == UIUserInterfaceStyleDark ||
            (isSheet && v.overrideUserInterfaceStyle != UIUserInterfaceStyleLight)) {
            if (!objc_getAssociatedObject(v, &kOrigOverrideStyleKey)) {
                objc_setAssociatedObject(v, &kOrigOverrideStyleKey, @(v.overrideUserInterfaceStyle), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            }
            v.overrideUserInterfaceStyle = UIUserInterfaceStyleLight;
            if (@available(iOS 17.0, *)) {
                v.traitOverrides.userInterfaceStyle = UIUserInterfaceStyleLight;
            }
        }
    }
}

static void restoreNestedNonViewLayers(CALayer *rootLayer) {
    if (!rootLayer) return;
    NSArray<CALayer *> *direct = rootLayer.sublayers;
    if (direct.count == 0) return;
    NSMutableArray<CALayer *> *layerStack = [NSMutableArray arrayWithCapacity:16];
    NSMutableArray<NSNumber *> *depthStack = [NSMutableArray arrayWithCapacity:16];
    for (CALayer *sl in direct) {
        [layerStack addObject:sl];
        [depthStack addObject:@(1)];
    }
    int visited = 0;
    while (layerStack.count > 0 && visited < 96) {
        CALayer *sl = layerStack.lastObject;
        NSInteger depth = depthStack.lastObject.integerValue;
        [layerStack removeLastObject];
        [depthStack removeLastObject];
        visited++;

        BOOL isViewLayer = [sl.delegate isKindOfClass:UIView.class];
        NSNumber *origSubShadow = objc_getAssociatedObject(sl, &kOrigShadowOpacityKey);
        if (origSubShadow) {
            sl.shadowOpacity = origSubShadow.floatValue;
            objc_setAssociatedObject(sl, &kOrigShadowOpacityKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        if ([sl isKindOfClass:CAGradientLayer.class]) {
            NSArray *origColors = objc_getAssociatedObject(sl, &kOrigGradColorsKey);
            if (origColors) {
                ((CAGradientLayer *)sl).colors = origColors;
                objc_setAssociatedObject(sl, &kOrigGradColorsKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            }
        } else if ([sl isKindOfClass:CAShapeLayer.class]) {
            restoreShapeLayer((CAShapeLayer *)sl);
        } else if (!isViewLayer && !isLayerInterceptedBG(sl)) {
            UIColor *origSubBg = objc_getAssociatedObject(sl, &kOrigLayerBgKey);
            if (origSubBg) {
                sl.backgroundColor = origSubBg.CGColor;
                objc_setAssociatedObject(sl, &kOrigLayerBgKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            }
        }

        // Only descend into non-UIView sublayer trees (e.g. Lottie animations / Encore nested vector layers).
        if (!isViewLayer && depth < 14) {
            NSArray<CALayer *> *children = sl.sublayers;
            for (CALayer *child in children) {
                if ([child.delegate isKindOfClass:UIView.class]) continue;
                [layerStack addObject:child];
                [depthStack addObject:@(depth + 1)];
            }
        }
    }
}

static void applyLightThemeToNestedNonViewLayers(CALayer *rootLayer, UIView *owner, BOOL overColored, BOOL isCardOrHeaderShadow) {
    if (!rootLayer || !owner) return;
    NSArray<CALayer *> *direct = rootLayer.sublayers;
    if (direct.count == 0) return;
    NSMutableArray<CALayer *> *layerStack = [NSMutableArray arrayWithCapacity:16];
    NSMutableArray<NSNumber *> *depthStack = [NSMutableArray arrayWithCapacity:16];
    for (CALayer *sl in direct) {
        [layerStack addObject:sl];
        [depthStack addObject:@(1)];
    }
    int visited = 0;
    while (layerStack.count > 0 && visited < 96) {
        CALayer *sl = layerStack.lastObject;
        NSInteger depth = depthStack.lastObject.integerValue;
        [layerStack removeLastObject];
        [depthStack removeLastObject];
        visited++;

        BOOL isViewLayer = [sl.delegate isKindOfClass:UIView.class];
        BOOL inVisibleStockTabBar = isInsideVisibleStockTabBar(owner);
        if (sl.hidden && !inVisibleStockTabBar) continue;

        if ([sl isKindOfClass:CAGradientLayer.class]) {
            applyThemeToGradientLayer((CAGradientLayer *)sl, owner);
        } else if ([sl isKindOfClass:CAShapeLayer.class]) {
            applyLightThemeToShapeLayer((CAShapeLayer *)sl, owner, overColored);
        } else if (!isViewLayer && !isLayerInterceptedBG(sl)) {
            UIColor *curSubBg = objc_getAssociatedObject(sl, &kOrigLayerBgKey);
            if (!curSubBg && sl.backgroundColor) {
                curSubBg = [UIColor colorWithCGColor:sl.backgroundColor];
            }
            UIColor *mappedSubBg = mapDarkBgToLightSized(curSubBg, owner, sl.bounds.size);
            if (mappedSubBg) {
                if (!objc_getAssociatedObject(sl, &kOrigLayerBgKey) && curSubBg) {
                    objc_setAssociatedObject(sl, &kOrigLayerBgKey, curSubBg, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                }
                if (!cgColorsNearlyEqual(sl.backgroundColor, mappedSubBg.CGColor)) {
                    [CATransaction begin];
                    [CATransaction setDisableActions:YES];
                    sl.backgroundColor = mappedSubBg.CGColor;
                    [CATransaction commit];
                }
            }
        }

        if (!isViewLayer && sl.shadowOpacity > 0.04f) {
            CGSize ssz = sl.bounds.size;
            if ((ssz.width >= 60.0 && ssz.height >= 32.0 && ssz.height <= 260.0) || isCardOrHeaderShadow) {
                if (!objc_getAssociatedObject(sl, &kOrigShadowOpacityKey)) {
                    objc_setAssociatedObject(sl, &kOrigShadowOpacityKey, @(sl.shadowOpacity), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                }
                sl.shadowOpacity = 0.0f;
            }
        }

        // Recurse through non-UIView sublayers (e.g. Lottie composition -> shape container -> CAShapeLayer)
        if (!isViewLayer && depth < 14) {
            NSArray<CALayer *> *children = sl.sublayers;
            for (CALayer *child in children) {
                if ([child.delegate isKindOfClass:UIView.class]) continue;
                [layerStack addObject:child];
                [depthStack addObject:@(depth + 1)];
            }
        }
    }
}

static void restoreOriginalThemeOnView(UIView *v) {
    syncSheetAndVisualEffectStyle(v);
    if (isInvertPageHostView(v)) {
        restoreInvertPageHostTheme(v);
    }
    restoreInvertFilterOnView(v);
    if (!isLayerInterceptedBG(v.layer)) {
        UIColor *origBg = objc_getAssociatedObject(v, &kOrigBgColorKey);
        if (origBg) {
            v.backgroundColor = origBg;
        }
        objc_setAssociatedObject(v, &kOrigBgColorKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);

        UIColor *origLBg = objc_getAssociatedObject(v.layer, &kOrigLayerBgKey);
        if (origLBg) {
            v.layer.backgroundColor = origLBg.CGColor;
        }
        objc_setAssociatedObject(v.layer, &kOrigLayerBgKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }

    UIColor *origBorder = objc_getAssociatedObject(v.layer, &kOrigBorderColorKey);
    if (origBorder) {
        v.layer.borderColor = origBorder.CGColor;
        objc_setAssociatedObject(v.layer, &kOrigBorderColorKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }

    NSNumber *origShadowOp = objc_getAssociatedObject(v.layer, &kOrigShadowOpacityKey);
    if (origShadowOp) {
        v.layer.shadowOpacity = origShadowOp.floatValue;
        objc_setAssociatedObject(v.layer, &kOrigShadowOpacityKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }

    if ([v.layer isKindOfClass:CAShapeLayer.class]) {
        restoreShapeLayer((CAShapeLayer *)v.layer);
    }

    restoreForegroundOnView(v);

    if ([v isKindOfClass:UINavigationBar.class]) {
        applyThemeToNavigationBar((UINavigationBar *)v);
    }

    if ([v.layer isKindOfClass:CAGradientLayer.class]) {
        NSArray *origColors = objc_getAssociatedObject(v.layer, &kOrigGradColorsKey);
        if (origColors) {
            ((CAGradientLayer *)v.layer).colors = origColors;
            objc_setAssociatedObject(v.layer, &kOrigGradColorsKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
    }
    restoreNestedNonViewLayers(v.layer);
}

static void applyLightThemeToEncoreIcon(UIView *v) {
    installEncoreIconHooksIfNeeded();
    if (!gEncoreIconCls || ![v isKindOfClass:gEncoreIconCls] || isObjectPinned(v)) return;
    initStaticCachesOnce();

    UIColor *targetTintForContents = encoreIconEffectiveMappedDarkColor(v);

    if ([v respondsToSelector:sSelForegroundColor] && [v respondsToSelector:sSelSetForegroundColor]) {
        UIColor *curFg = ((UIColor *(*)(id, SEL))objc_msgSend)(v, sSelForegroundColor);
        if (curFg && (isSpotifyGreen(curFg) || isHighSaturationColor(curFg))) {
            objc_setAssociatedObject(v, &kOrigIconFgKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        } else {
            UIColor *baseFg = curFg ?: objc_getAssociatedObject(v, &kOrigIconFgKey);
            UIColor *mappedFg = mapLightTextToDarkForView(baseFg, v);
            if (mappedFg) {
                if (!objc_getAssociatedObject(v, &kOrigIconFgKey) && baseFg) {
                    objc_setAssociatedObject(v, &kOrigIconFgKey, baseFg, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                }
                if (!curFg || ![curFg isEqual:mappedFg]) {
                    ((void (*)(id, SEL, UIColor *))objc_msgSend)(v, sSelSetForegroundColor, mappedFg);
                }
            }
        }
    }
    if ([v respondsToSelector:sSelActiveForegroundColor] && [v respondsToSelector:sSelSetActiveForegroundColor]) {
        UIColor *curAct = ((UIColor *(*)(id, SEL))objc_msgSend)(v, sSelActiveForegroundColor);
        if (curAct && (isSpotifyGreen(curAct) || isHighSaturationColor(curAct))) {
            objc_setAssociatedObject(v, &kOrigIconActiveFgKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        } else {
            UIColor *baseAct = curAct ?: objc_getAssociatedObject(v, &kOrigIconActiveFgKey);
            UIColor *mappedAct = mapLightTextToDarkForView(baseAct, v);
            if (mappedAct) {
                if (!objc_getAssociatedObject(v, &kOrigIconActiveFgKey) && baseAct) {
                    objc_setAssociatedObject(v, &kOrigIconActiveFgKey, baseAct, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                }
                if (!curAct || ![curAct isEqual:mappedAct]) {
                    ((void (*)(id, SEL, UIColor *))objc_msgSend)(v, sSelSetActiveForegroundColor, mappedAct);
                }
            }
        }
    }
    // If the icon already has a rasterized CGImage in layer.contents (e.g. written via Swift direct dispatch),
    // immediately tint it in place with zero animation so there is never a white frame!
    id curContents = v.layer.contents;
    if (targetTintForContents && curContents && CFGetTypeID((__bridge CFTypeRef)curContents) == CGImageGetTypeID()) {
        NSDictionary *lastInfo = objc_getAssociatedObject(v.layer, &kLastTintedIconInfoKey);
        unsigned long long curPtr = (unsigned long long)(uintptr_t)(__bridge void *)curContents;
        if (lastInfo &&
            [lastInfo[@"res"] unsignedLongLongValue] == curPtr &&
            [lastInfo[@"tint"] isEqual:targetTintForContents]) {
            return;
        }
        id origContents = objc_getAssociatedObject(v.layer, &kOrigLayerContentsKey) ?: curContents;
        if (!objc_getAssociatedObject(v.layer, &kOrigLayerContentsKey)) {
            objc_setAssociatedObject(v.layer, &kOrigLayerContentsKey, origContents, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        CGImageRef tinted = createTintedCGImage((__bridge CGImageRef)origContents, targetTintForContents);
        if (tinted) {
            [CATransaction begin];
            [CATransaction setDisableActions:YES];
            v.layer.contents = (__bridge id)tinted;
            [CATransaction commit];
            objc_setAssociatedObject(v.layer, &kLastTintedIconInfoKey, @{
                @"res": @((unsigned long long)(uintptr_t)(void *)tinted),
                @"tint": targetTintForContents,
            }, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            CGImageRelease(tinted);
        }
    }
}

static void EeveeApplyThemeToSingleView(UIView *v) {
    if (!v) return;
    if (!EeveeIsLightThemeActive() && !atomic_load_explicit(&gHasEverAppliedLightTheme, memory_order_relaxed)) return;
    if (isInsideOwnView(v)) return;
    if ([v isKindOfClass:UIWindow.class]) {
        syncWindowBackground((UIWindow *)v);
        return;
    }
    if ([v isKindOfClass:UITabBar.class]) return;
    uint64_t clsFlags = getClassFlags(v.class);
    if (clsFlags & EeveeClsFlagUITabBarInternal) return;

    if ([v isKindOfClass:UIVisualEffectView.class]) {
        BOOL prev = gThemeApplying;
        gThemeApplying = YES;
        syncSheetAndVisualEffectStyle(v);
        gThemeApplying = prev;
        return;
    }

    uint64_t gen = currentThemeGeneration();
    objc_setAssociatedObject(v, &kViewThemeGenKey, @(gen), OBJC_ASSOCIATION_RETAIN_NONATOMIC);

    BOOL prevApplying = gThemeApplying;
    gThemeApplying = YES;

    @try {
        if (!EeveeIsLightThemeActive()) {
            restoreOriginalThemeOnView(v);
            return;
        }
        markLightThemeApplied();

        // Sync sheet / modal container overrideUserInterfaceStyle BEFORE skipped-context check (handles UIDropShadowView!)
        syncSheetAndVisualEffectStyle(v);

        // Pure SwiftUI hardcoded-dark pages (Profile "Add playlists"): adapt the whole page with one invert filter.
        if (clsFlags & EeveeClsFlagInvertPageHost) {
            applyInvertPageHostTheme(v);
            return;
        }

        BOOL protDark = NO;
        if (isInSkippedContext(v, &protDark)) {
            if (protDark) restoreOriginalThemeOnView(v);
            return;
        }

        // Pure SwiftUI dark-hardcoded sheets (e.g. Connect DevicePicker): apply hue-preserving luminance-inversion CAFilter
        if (isSwiftUIDarkHardcodedSheetHost(v)) {
            applyLightInvertFilterIfNeeded(v);
        }

        // 1. Background surface remapping (respect EeveeInterceptBackground transparent layers)
        if (!isLayerInterceptedBG(v.layer)) {
            UIColor *liveBg = v.backgroundColor;
            if (liveBg && (isSpotifyGreen(liveBg) || isTintedSurfaceColor(liveBg))) {
                clearAssociatedObjectIfPresent(v, &kOrigBgColorKey);
            } else {
                UIColor *origBg = objc_getAssociatedObject(v, &kOrigBgColorKey);
                UIColor *curBg = origBg ?: liveBg;
                UIColor *mappedBg = mapDarkBgToLight(curBg, v);
                if (mappedBg) {
                    if (!origBg) {
                        objc_setAssociatedObject(v, &kOrigBgColorKey, curBg, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                    }
                    v.backgroundColor = mappedBg;
                }
            }
            if (v.layer) {
                if (v.layer.backgroundColor &&
                    (isCGColorSpotifyGreen(v.layer.backgroundColor) || isCGColorTintedSurface(v.layer.backgroundColor))) {
                    clearAssociatedObjectIfPresent(v.layer, &kOrigLayerBgKey);
                } else {
                    UIColor *origLBg = objc_getAssociatedObject(v.layer, &kOrigLayerBgKey);
                    UIColor *curLBg = origLBg;
                    if (!curLBg && v.layer.backgroundColor && isCGColorVisible(v.layer.backgroundColor, NULL, NULL, NULL, NULL)) {
                        curLBg = [UIColor colorWithCGColor:v.layer.backgroundColor];
                    }
                    if (curLBg) {
                        UIColor *mappedLBg = mapDarkBgToLight(curLBg, v);
                        if (mappedLBg) {
                            if (!origLBg) {
                                objc_setAssociatedObject(v.layer, &kOrigLayerBgKey, curLBg, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                            }
                            v.layer.backgroundColor = mappedLBg.CGColor;
                        }
                    }
                }
            }
        }

        // 1B. Remove heavy dark-mode drop shadows from headers & cards (including Settings 3 quick-toggle cards!) in Light Mode
        CGSize vs = v.bounds.size;
        BOOL isCardOrHeaderShadow = (vs.width >= 60.0 && vs.height >= 32.0 && vs.height <= 260.0) ||
                                    ((clsFlags & EeveeClsFlagHeaderOrShadow) != 0);
        if (v.layer && v.layer.shadowOpacity > 0.04f && isCardOrHeaderShadow) {
            if (!objc_getAssociatedObject(v.layer, &kOrigShadowOpacityKey)) {
                objc_setAssociatedObject(v.layer, &kOrigShadowOpacityKey, @(v.layer.shadowOpacity), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            }
            v.layer.shadowOpacity = 0.0f;
        }

        // 2. Own layer gradients & shapes
        if ([v.layer isKindOfClass:CAGradientLayer.class]) {
            applyThemeToGradientLayer((CAGradientLayer *)v.layer, v);
        }

        BOOL overColored = isOverColoredOrPhotoSurface(v);

        if ([v.layer isKindOfClass:CAShapeLayer.class]) {
            applyLightThemeToShapeLayer((CAShapeLayer *)v.layer, v, overColored);
        }

        // 2B. Recursively adapt all nested non-UIView sublayers (plain CALayer backgrounds, gradients, shadows,
        // Encore CAShapeLayer cards/buttons, and deeply nested Lottie vector icons like the mini player "+" button!)
        applyLightThemeToNestedNonViewLayers(v.layer, v, overColored, isCardOrHeaderShadow);

        // 3. Protect white text/icons over colorful category cards, promo cards, or photo artwork
        if (overColored) {
            if (!isLayerInterceptedBG(v.layer) &&
                (isInsideDarkOrColoredPromoCard(v) || isOverFullBleedMediaCard(v) || isInsideBrowseCategoryCard(v))) {
                UIColor *origBg = objc_getAssociatedObject(v, &kOrigBgColorKey);
                if (origBg) {
                    v.backgroundColor = origBg;
                    objc_setAssociatedObject(v, &kOrigBgColorKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                }
                UIColor *origLBg = objc_getAssociatedObject(v.layer, &kOrigLayerBgKey);
                if (origLBg) {
                    v.layer.backgroundColor = origLBg.CGColor;
                    objc_setAssociatedObject(v.layer, &kOrigLayerBgKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                }
            }
            restoreForegroundOnView(v);
            UIColor *origBorder = objc_getAssociatedObject(v.layer, &kOrigBorderColorKey);
            if (origBorder) {
                v.layer.borderColor = origBorder.CGColor;
                objc_setAssociatedObject(v.layer, &kOrigBorderColorKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            }
            return;
        }

        // 3A. Borders
        if (v.layer && v.layer.borderWidth > 0.0f && v.layer.borderColor != NULL) {
            UIColor *baseBC = objc_getAssociatedObject(v.layer, &kOrigBorderColorKey) ?: [UIColor colorWithCGColor:v.layer.borderColor];
            UIColor *mappedBC = mapLightBorderToDark(baseBC);
            if (mappedBC) {
                if (!objc_getAssociatedObject(v.layer, &kOrigBorderColorKey)) {
                    objc_setAssociatedObject(v.layer, &kOrigBorderColorKey, baseBC, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                }
                v.layer.borderColor = mappedBC.CGColor;
            }
        }

        // 3B. SPTEncoreIconView vector icons & visible stock TabBar touch sync
        installEncoreIconHooksIfNeeded();
        if (isInsideVisibleStockTabBar(v)) {
            installStockTabBarInteractionHookIfNeeded();
        }
        if (gEncoreIconCls && [v isKindOfClass:gEncoreIconCls]) {
            applyLightThemeToEncoreIcon(v);
        }

        // 3C. Labels, NavBars, TextViews
        if ([v isKindOfClass:UILabel.class] && !isObjectPinned(v)) {
            UILabel *lbl = (UILabel *)v;
            // Capture original attributedText BEFORE mutating lbl.textColor so UIKit does not overwrite
            // per-run foreground colors before we cache them; discard stale cache if text changed (e.g. track skip).
            NSAttributedString *cachedAttr = objc_getAssociatedObject(lbl, &kOrigAttrTextKey);
            NSAttributedString *liveAttr = lbl.attributedText;
            if (cachedAttr && liveAttr && ![cachedAttr.string isEqualToString:liveAttr.string]) {
                objc_setAssociatedObject(lbl, &kOrigAttrTextKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                cachedAttr = nil;
            }
            NSAttributedString *baseAttr = cachedAttr ?: liveAttr;
            BOOL hasExplicitAttrFont = attributedStringHasExplicitFont(baseAttr);

            UIColor *liveTC = lbl.textColor;
            UIColor *savedTC = objc_getAssociatedObject(lbl, &kOrigTextColorKey);
            UIColor *origColorHint = savedTC ?: liveTC;
            if (liveTC && (isSpotifyGreen(liveTC) || isHighSaturationColor(liveTC))) {
                if (savedTC) {
                    objc_setAssociatedObject(lbl, &kOrigTextColorKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                }
            } else {
                UIColor *baseTC = liveTC ?: savedTC;
                UIColor *mappedTC = mapLightTextToDarkForView(baseTC, lbl);
                if (mappedTC) {
                    if (!savedTC) {
                        objc_setAssociatedObject(lbl, &kOrigTextColorKey, baseTC, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                    }
                    if (isInsideNowPlayingBar(lbl) && !isPrimaryNowPlayingTextColor(baseTC)) {
                        mappedTC = [UIColor colorWithWhite:0.26 alpha:0.92];
                    }
                    lbl.textColor = mappedTC;
                }
            }
            if (isInsideNowPlayingBar(lbl) && !hasExplicitAttrFont) {
                applyLightFontToNowPlayingLabel(lbl, origColorHint);
            }
            if (baseAttr.length > 0) {
                NSAttributedString *mappedAttr = mapAttributedTextToLightForView(baseAttr, lbl);
                if (mappedAttr) {
                    if (!objc_getAssociatedObject(lbl, &kOrigAttrTextKey)) {
                        objc_setAssociatedObject(lbl, &kOrigAttrTextKey, [baseAttr copy], OBJC_ASSOCIATION_COPY_NONATOMIC);
                    }
                    lbl.attributedText = mappedAttr;
                }
            }
        } else if ([v isKindOfClass:UINavigationBar.class]) {
            applyThemeToNavigationBar((UINavigationBar *)v);
        } else if ([v isKindOfClass:UITextView.class]) {
            UITextView *tv = (UITextView *)v;
            syncKeyboardAppearanceOnInputView(tv, YES);
            applyLightTextAttributesOnTextView(tv);
        } else if ([v isKindOfClass:UISearchBar.class]) {
            syncKeyboardAppearanceOnInputView(v, YES);
        }

        // 3E. UIImageView / UIButton / UITextField / Controls
        if ([v isKindOfClass:UIImageView.class]) {
            UIImageView *iv = (UIImageView *)v;
            UIImage *baseImg = objc_getAssociatedObject(iv, &kOrigImageKey) ?: iv.image;
            BOOL isStretchableBg = (baseImg && !UIEdgeInsetsEqualToEdgeInsets(baseImg.capInsets, UIEdgeInsetsZero));
            BOOL isWideImage = (iv.bounds.size.width > 60.0 || iv.bounds.size.height > 60.0);
            if (!isStretchableBg && !isWideImage && isSmallMonochromeWhiteIcon(baseImg)) {
                if (!objc_getAssociatedObject(iv, &kOrigImageKey)) {
                    objc_setAssociatedObject(iv, &kOrigImageKey, baseImg, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                }
                if (!objc_getAssociatedObject(iv, &kOrigTintColorKey) && iv.tintColor) {
                    objc_setAssociatedObject(iv, &kOrigTintColorKey, iv.tintColor, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                }
                iv.image = [baseImg imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
                iv.tintColor = [UIColor colorWithWhite:0.08 alpha:1.0];
            } else if (isStretchableBg || (isWideImage && baseImg && baseImg.renderingMode == UIImageRenderingModeAlwaysTemplate) ||
                       (baseImg && baseImg.renderingMode == UIImageRenderingModeAlwaysTemplate && looksLikeStandaloneLightPageChip(iv, iv.bounds.size))) {
                // Stretchable white/dark pill button background image (e.g. Settings "Log out" button or filter chips):
                // map to crisp light-gray pill instead of blacking it out!
                UIColor *baseTint = objc_getAssociatedObject(iv, &kOrigTintColorKey) ?: iv.tintColor;
                CGFloat tr = 0, tg = 0, tb = 0, ta = 0;
                if (isColorVisible(baseTint, &tr, &tg, &tb, &ta) && (MAX(tr, MAX(tg, tb)) - MIN(tr, MIN(tg, tb))) <= 0.09) {
                    CGFloat luma = 0.299 * tr + 0.587 * tg + 0.114 * tb;
                    BOOL isChipTint = looksLikeStandaloneLightPageChip(iv, iv.bounds.size) && luma <= 0.78;
                    if (luma >= 0.88 || luma <= 0.30 || isChipTint) {
                        if (!objc_getAssociatedObject(iv, &kOrigTintColorKey) && baseTint) {
                            objc_setAssociatedObject(iv, &kOrigTintColorKey, baseTint, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                        }
                        iv.tintColor = [UIColor colorWithRed:0.922 green:0.922 blue:0.945 alpha:1.0];
                    }
                }
            } else {
                UIColor *baseTint = objc_getAssociatedObject(iv, &kOrigTintColorKey) ?: iv.tintColor;
                UIColor *mappedTint = mapLightTextToDarkForView(baseTint, iv);
                if (mappedTint) {
                    if (!objc_getAssociatedObject(iv, &kOrigTintColorKey)) {
                        objc_setAssociatedObject(iv, &kOrigTintColorKey, baseTint, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                    }
                    iv.tintColor = mappedTint;
                }
            }
        } else if ([v isKindOfClass:UIButton.class]) {
            UIButton *btn = (UIButton *)v;
            UIColor *baseBTC = objc_getAssociatedObject(btn, &kOrigBtnTitleColorKey) ?: [btn titleColorForState:UIControlStateNormal];
            UIColor *mappedBTC = mapLightTextToDarkForView(baseBTC, btn);
            if (mappedBTC) {
                if (!objc_getAssociatedObject(btn, &kOrigBtnTitleColorKey)) {
                    objc_setAssociatedObject(btn, &kOrigBtnTitleColorKey, baseBTC, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                }
                [btn setTitleColor:mappedBTC forState:UIControlStateNormal];
            }
            NSAttributedString *baseBtnAttr = objc_getAssociatedObject(btn, &kOrigBtnAttrTitleKey) ?: [btn attributedTitleForState:UIControlStateNormal];
            if (baseBtnAttr.length > 0) {
                NSAttributedString *mappedBA = mapAttributedTextToLightForView(baseBtnAttr, btn);
                if (mappedBA) {
                    if (!objc_getAssociatedObject(btn, &kOrigBtnAttrTitleKey)) {
                        objc_setAssociatedObject(btn, &kOrigBtnAttrTitleKey, [baseBtnAttr copy], OBJC_ASSOCIATION_COPY_NONATOMIC);
                    }
                    [btn setAttributedTitle:mappedBA forState:UIControlStateNormal];
                }
            }
            if (@available(iOS 15.0, *)) {
                UIButtonConfiguration *cfg = btn.configuration;
                if (cfg) {
                    UIButtonConfiguration *copyCfg = nil;
                    UIColor *baseFg = objc_getAssociatedObject(btn, &kOrigBtnCfgFgKey) ?: cfg.baseForegroundColor;
                    UIColor *mappedFg = mapLightTextToDarkForView(baseFg, btn);
                    if (mappedFg) {
                        if (!objc_getAssociatedObject(btn, &kOrigBtnCfgFgKey) && baseFg) {
                            objc_setAssociatedObject(btn, &kOrigBtnCfgFgKey, baseFg, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                        }
                        if (!copyCfg) copyCfg = [cfg copy];
                        copyCfg.baseForegroundColor = mappedFg;
                    }
                    NSAttributedString *baseCfgAttr = objc_getAssociatedObject(btn, &kOrigBtnCfgAttrTitleKey) ?: cfg.attributedTitle;
                    if (baseCfgAttr.length > 0) {
                        NSAttributedString *mappedCfgAttr = mapAttributedTextToLightForView(baseCfgAttr, btn);
                        if (mappedCfgAttr) {
                            if (!objc_getAssociatedObject(btn, &kOrigBtnCfgAttrTitleKey)) {
                                objc_setAssociatedObject(btn, &kOrigBtnCfgAttrTitleKey, [baseCfgAttr copy], OBJC_ASSOCIATION_COPY_NONATOMIC);
                            }
                            if (!copyCfg) copyCfg = [cfg copy];
                            copyCfg.attributedTitle = mappedCfgAttr;
                        }
                    }
                    UIImage *baseCfgImg = objc_getAssociatedObject(btn, &kOrigBtnCfgImageKey) ?: cfg.image;
                    if (baseCfgImg && isSmallMonochromeWhiteIcon(baseCfgImg)) {
                        if (!objc_getAssociatedObject(btn, &kOrigBtnCfgImageKey)) {
                            objc_setAssociatedObject(btn, &kOrigBtnCfgImageKey, baseCfgImg, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                        }
                        if (!copyCfg) copyCfg = [cfg copy];
                        copyCfg.image = [baseCfgImg imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
                        if (!mappedFg) {
                            if (!objc_getAssociatedObject(btn, &kOrigBtnCfgFgKey) && cfg.baseForegroundColor) {
                                objc_setAssociatedObject(btn, &kOrigBtnCfgFgKey, cfg.baseForegroundColor, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                            }
                            copyCfg.baseForegroundColor = [UIColor colorWithWhite:0.08 alpha:1.0];
                        }
                    }
                    UIColor *liveCfgBg = cfg.baseBackgroundColor;
                    if (liveCfgBg && (isSpotifyGreen(liveCfgBg) || isTintedSurfaceColor(liveCfgBg))) {
                        clearAssociatedObjectIfPresent(btn, &kOrigBtnCfgBgKey);
                    } else {
                        UIColor *baseBg = objc_getAssociatedObject(btn, &kOrigBtnCfgBgKey) ?: liveCfgBg;
                        UIColor *mappedBg = mapDarkBgToLight(baseBg, btn);
                        if (mappedBg) {
                            if (!objc_getAssociatedObject(btn, &kOrigBtnCfgBgKey) && baseBg) {
                                objc_setAssociatedObject(btn, &kOrigBtnCfgBgKey, baseBg, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                            }
                            if (!copyCfg) copyCfg = [cfg copy];
                            copyCfg.baseBackgroundColor = mappedBg;
                        }
                    }
                    UIColor *liveCfgBgV = cfg.background.backgroundColor;
                    if (liveCfgBgV && (isSpotifyGreen(liveCfgBgV) || isTintedSurfaceColor(liveCfgBgV))) {
                        clearAssociatedObjectIfPresent(btn, &kOrigBtnCfgBgViewKey);
                    } else {
                        UIColor *baseBgV = objc_getAssociatedObject(btn, &kOrigBtnCfgBgViewKey) ?: liveCfgBgV;
                        UIColor *mappedBgV = mapDarkBgToLight(baseBgV, btn);
                        if (mappedBgV) {
                            if (!objc_getAssociatedObject(btn, &kOrigBtnCfgBgViewKey) && baseBgV) {
                                objc_setAssociatedObject(btn, &kOrigBtnCfgBgViewKey, baseBgV, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                            }
                            if (!copyCfg) copyCfg = [cfg copy];
                            copyCfg.background.backgroundColor = mappedBgV;
                        }
                    }
                    if (copyCfg) {
                        btn.configuration = copyCfg;
                    }
                }
            }
            BOOL isWideTextPill = (btn.bounds.size.width > 60.0 && viewContainsLabel(btn));
            BOOL anyConvertedIcon = NO;
            if (!isWideTextPill) {
                UIControlState iconStates[3] = { UIControlStateNormal, UIControlStateSelected, UIControlStateHighlighted };
                const void *iconKeys[3] = { &kOrigImageKey, &kOrigBtnImgSelectedKey, &kOrigBtnImgHighlightedKey };
                for (int si = 0; si < 3; si++) {
                    UIImage *baseStImg = objc_getAssociatedObject(btn, iconKeys[si]) ?: [btn imageForState:iconStates[si]];
                    if (baseStImg && isSmallMonochromeWhiteIcon(baseStImg)) {
                        if (!objc_getAssociatedObject(btn, iconKeys[si])) {
                            objc_setAssociatedObject(btn, iconKeys[si], baseStImg, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                        }
                        [btn setImage:[baseStImg imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate] forState:iconStates[si]];
                        anyConvertedIcon = YES;
                    }
                }
            }
            if (anyConvertedIcon) {
                if (!objc_getAssociatedObject(btn, &kOrigTintColorKey) && btn.tintColor) {
                    objc_setAssociatedObject(btn, &kOrigTintColorKey, btn.tintColor, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                }
                btn.tintColor = [UIColor colorWithWhite:0.08 alpha:1.0];
                if (btn.imageView) btn.imageView.tintColor = [UIColor colorWithWhite:0.08 alpha:1.0];
            } else if (!isWideTextPill) {
                UIColor *baseTint = objc_getAssociatedObject(btn, &kOrigTintColorKey) ?: btn.tintColor;
                UIColor *mappedTint = mapLightTextToDarkForView(baseTint, btn);
                if (mappedTint) {
                    if (!objc_getAssociatedObject(btn, &kOrigTintColorKey)) {
                        objc_setAssociatedObject(btn, &kOrigTintColorKey, baseTint, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                    }
                    btn.tintColor = mappedTint;
                    if (btn.imageView) btn.imageView.tintColor = mappedTint;
                }
            }
        } else if ([v isKindOfClass:UITextField.class]) {
            UITextField *tf = (UITextField *)v;
            syncKeyboardAppearanceOnInputView(tf, YES);
            applyLightTextAttributesOnTextField(tf);
            UIColor *baseTint = objc_getAssociatedObject(tf, &kOrigTintColorKey) ?: tf.tintColor;
            UIColor *mappedTint = mapLightTextToDarkForView(baseTint, tf);
            if (mappedTint) {
                if (!objc_getAssociatedObject(tf, &kOrigTintColorKey) && baseTint) {
                    objc_setAssociatedObject(tf, &kOrigTintColorKey, baseTint, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                }
                tf.tintColor = mappedTint;
            }
        } else if ((clsFlags & EeveeClsFlagTintControlNamed) != 0 ||
                   [v isKindOfClass:UIControl.class] ||
                   isInsideNowPlayingBar(v)) {
            UIColor *baseTint = objc_getAssociatedObject(v, &kOrigTintColorKey) ?: v.tintColor;
            UIColor *mappedTint = mapLightTextToDarkForView(baseTint, v);
            if (mappedTint) {
                if (!objc_getAssociatedObject(v, &kOrigTintColorKey)) {
                    objc_setAssociatedObject(v, &kOrigTintColorKey, baseTint, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                }
                v.tintColor = mappedTint;
            }
        }
    } @catch (NSException *ex) {
        (void)ex;
    } @finally {
        gThemeApplying = prevApplying;
    }
}

void EeveeApplyThemeToSubtree(UIView *view) {
    if (!view || !NSThread.isMainThread) return;
    if (!EeveeIsLightThemeActive() && !atomic_load_explicit(&gHasEverAppliedLightTheme, memory_order_relaxed)) return;
    forEachViewExcludingOwnSubtree(view, ^(UIView *v, BOOL *stop) {
        (void)stop;
        EeveeApplyThemeToSingleView(v);
    });
}

#pragma mark - Status Bar Subclass Swizzling & VC Traversal

static BOOL classDirectlyImplementsSelector(Class cls, SEL sel) {
    unsigned int count = 0;
    Method *methods = class_copyMethodList(cls, &count);
    BOOL found = NO;
    for (unsigned int i = 0; i < count; i++) {
        if (method_getName(methods[i]) == sel) {
            found = YES;
            break;
        }
    }
    if (methods) free(methods);
    return found;
}

static BOOL isStatusBarProtectedDarkVC(UIViewController *vc) {
    if (!vc) return NO;
    if (isProtectedDarkVC(vc)) return YES;
    UIViewController *pres = vc.presentedViewController;
    int guard = 0;
    while (pres && guard++ < 6) {
        if (isProtectedDarkVC(pres)) return YES;
        pres = pres.presentedViewController;
    }
    return NO;
}

static void ensureStatusBarStyleHookedForClass(Class cls) {
    if (!cls || cls == UIViewController.class) return;
    if (!gHookedStatusBarClasses) {
        gHookedStatusBarClasses = CFSetCreateMutable(kCFAllocatorDefault, 0, NULL);
    }
    if (CFSetContainsValue(gHookedStatusBarClasses, (__bridge const void *)cls)) return;
    CFSetAddValue(gHookedStatusBarClasses, (__bridge const void *)cls);

    Class sup = class_getSuperclass(cls);
    if (sup && sup != UIViewController.class && sup != UIResponder.class && sup != NSObject.class) {
        ensureStatusBarStyleHookedForClass(sup);
    }

    SEL sel = @selector(preferredStatusBarStyle);
    if (!classDirectlyImplementsSelector(cls, sel)) return;

    Method m = class_getInstanceMethod(cls, sel);
    if (!m) return;
    IMP curIMP = method_getImplementation(m);
    if (curIMP == gBaseStatusBarStyleIMP) return;

    __block IMP orig = curIMP;
    IMP imp = imp_implementationWithBlock(^UIStatusBarStyle(UIViewController *selfObj) {
        if (EeveeIsLightThemeActive() && !isStatusBarProtectedDarkVC(selfObj)) {
            if (@available(iOS 13.0, *)) {
                return UIStatusBarStyleDarkContent;
            }
        }
        return orig ? ((UIStatusBarStyle (*)(id, SEL))orig)(selfObj, sel) : UIStatusBarStyleLightContent;
    });
    orig = method_setImplementation(m, imp);
}

static void syncVCInterfaceStyle(UIViewController *vc) {
    if (!vc || gInViewDidLoadDepth > 0) return;
    BOOL lightActive = EeveeIsLightThemeActive();
    if (!lightActive && !atomic_load_explicit(&gHasEverAppliedLightTheme, memory_order_relaxed)) {
        if (@available(iOS 13.0, *)) {
            UIUserInterfaceStyle target = isProtectedDarkVC(vc) ? UIUserInterfaceStyleDark : EeveeTargetInterfaceStyle();
            if (vc.overrideUserInterfaceStyle != target) {
                vc.overrideUserInterfaceStyle = target;
            }
        }
        return;
    }
    ensureStatusBarStyleHookedForClass(object_getClass(vc));
    if (@available(iOS 13.0, *)) {
        if (isProtectedDarkVC(vc)) {
            if (vc.overrideUserInterfaceStyle != UIUserInterfaceStyleDark) {
                vc.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
            }
            if (vc.isViewLoaded && vc.view) {
                BOOL prev = gThemeApplying;
                gThemeApplying = YES;
                UIView *anc = vc.view.superview;
                for (int up = 0; anc && up < 18 && ![anc isKindOfClass:UIWindow.class]; up++) {
                    if (isSheetOrModalContainerView(anc) && anc.overrideUserInterfaceStyle != UIUserInterfaceStyleDark) {
                        anc.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
                    }
                    anc = anc.superview;
                }
                gThemeApplying = prev;
            }
            return;
        }
        UIUserInterfaceStyle target = EeveeTargetInterfaceStyle();
        if (vc.overrideUserInterfaceStyle != target) {
            vc.overrideUserInterfaceStyle = target;
        }
        // Also walk up ancestor sheet containers (UIDropShadowView / _UIDropShadowClippingView, up to 18 levels deep
        // for Navigation-wrapped sheets like AddToPlaylist!) so iOS 26 Liquid Glass sheets adopt light glass,
        // and sync dimming backdrops + sheet grabbers/canvases uniformly.
        if (vc.isViewLoaded && vc.view) {
            UIView *sheetHost = enclosingSheetContainer(vc.view);
            UIView *anc = vc.view.superview;
            for (int up = 0; anc && up < 18 && ![anc isKindOfClass:UIWindow.class]; up++) {
                BOOL prev = gThemeApplying;
                gThemeApplying = YES;
                syncSheetAndVisualEffectStyle(anc);
                gThemeApplying = prev;
                if (isInsideSheetContainer(anc)) {
                    EeveeApplyThemeToSingleView(anc);
                }
                anc = anc.superview;
            }
            if (sheetHost && sheetHost.superview && EeveeIsLightThemeActive() && !subtreeContainsProtectedDarkView(sheetHost)) {
                for (UIView *sib in sheetHost.superview.subviews) {
                    if (sib == sheetHost) continue;
                    if (getClassFlags(sib.class) & EeveeClsFlagDimming) {
                        EeveeApplyThemeToSingleView(sib);
                    }
                }
            }
        }
        if ([vc isKindOfClass:UINavigationController.class]) {
            UINavigationController *nc = (UINavigationController *)vc;
            if (nc.navigationBar) {
                BOOL prev = gThemeApplying;
                gThemeApplying = YES;
                applyThemeToNavigationBar(nc.navigationBar);
                gThemeApplying = prev;
            }
        }
    }
}

static void collectAllVCs(UIViewController *vc, NSMutableArray<UIViewController *> *outVCs, NSHashTable<UIViewController *> *seen) {
    if (!vc || [seen containsObject:vc]) return;
    [seen addObject:vc];
    [outVCs addObject:vc];

    if (vc.presentedViewController) {
        collectAllVCs(vc.presentedViewController, outVCs, seen);
    }
    if ([vc isKindOfClass:UINavigationController.class]) {
        for (UIViewController *navChild in ((UINavigationController *)vc).viewControllers) {
            collectAllVCs(navChild, outVCs, seen);
        }
    }
    if ([vc isKindOfClass:UITabBarController.class]) {
        for (UIViewController *tabChild in ((UITabBarController *)vc).viewControllers) {
            collectAllVCs(tabChild, outVCs, seen);
        }
    }
    for (UIViewController *child in vc.childViewControllers) {
        collectAllVCs(child, outVCs, seen);
    }
}

static BOOL isNormalAppWindow(UIWindow * _Nullable w) {
    if (!w) return NO;
    // Include app launch/splash overlay windows slightly above Normal while excluding system StatusBar/Keyboard windows.
    if (w.windowLevel < UIWindowLevelNormal || w.windowLevel >= UIWindowLevelStatusBar) return NO;
    const char *cn = class_getName(w.class);
    if (cn && (strstr(cn, "TextEffects") != NULL || strstr(cn, "Keyboard") != NULL ||
               strstr(cn, "StatusBar") != NULL || strstr(cn, "HUD") != NULL)) {
        return NO;
    }
    return YES;
}

static void syncWindowBackground(UIWindow *w) {
    if (!isNormalAppWindow(w)) return;
    BOOL prev = gThemeApplying;
    gThemeApplying = YES;
    if (EeveeIsLightThemeActive()) {
        id saved = objc_getAssociatedObject(w, &kOrigWindowBgColorKey);
        UIColor *cur = (saved && saved != NSNull.null) ? (UIColor *)saved : (saved == NSNull.null ? nil : w.backgroundColor);
        UIColor *mapped = cur ? mapDarkBgToLight(cur, w) : UIColor.whiteColor;
        if (mapped) {
            if (!saved) {
                objc_setAssociatedObject(w, &kOrigWindowBgColorKey, cur ?: NSNull.null, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            }
            if (![w.backgroundColor isEqual:mapped]) {
                w.backgroundColor = mapped;
            }
        }
    } else {
        id saved = objc_getAssociatedObject(w, &kOrigWindowBgColorKey);
        if (saved) {
            w.backgroundColor = (saved == NSNull.null) ? nil : (UIColor *)saved;
            objc_setAssociatedObject(w, &kOrigWindowBgColorKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
    }
    gThemeApplying = prev;
}

static void prepareWindowBeforeDisplay(UIWindow *w) {
    static BOOL sPreparingWindow = NO;
    if (sPreparingWindow || !NSThread.isMainThread || gThemeApplying || !isNormalAppWindow(w)) return;
    sPreparingWindow = YES;
    @try {
        // Resolve real OS style using this window / scene BEFORE the first splash frame is committed to screen.
        BOOL nowLight = computeShouldUseLightThemeForWindow(EeveeGetAppearanceMode(), w);
        BOOL wasLight = EeveeIsLightThemeActive();
        if (nowLight) markLightThemeApplied();
        if (nowLight != wasLight) {
            atomic_store_explicit(&gIsLightTheme, nowLight ? true : false, memory_order_relaxed);
            bumpThemeGeneration();
        }
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        syncWindowBackground(w);
        if (w.rootViewController && w.rootViewController.isViewLoaded) {
            syncVCInterfaceStyle(w.rootViewController);
        }
        if (EeveeIsLightThemeActive() || nowLight != wasLight) {
            EeveeApplyThemeToSubtree(w);
        }
        [CATransaction commit];
    } @finally {
        sPreparingWindow = NO;
    }
}

static void EeveeRefreshThemeAcrossAllWindows(BOOL animated) {
    uint64_t gen = currentThemeGeneration();
    void (^work)(void) = ^{
        NSHashTable<UIView *> *visitedViews = [NSHashTable hashTableWithOptions:NSHashTableObjectPointerPersonality];
        for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
            if (![scene isKindOfClass:UIWindowScene.class]) continue;
            UIWindowScene *ws = (UIWindowScene *)scene;
            for (UIWindow *w in ws.windows) {
                if (!isNormalAppWindow(w)) {
                    continue;
                }
                if (@available(iOS 13.0, *)) {
                    // Keep window Unspecified so traitCollectionDidChange always receives true OS system changes.
                    w.overrideUserInterfaceStyle = UIUserInterfaceStyleUnspecified;
                }
                syncWindowBackground(w);

                forEachViewExcludingOwnSubtree(w, ^(UIView *v, BOOL *stop) {
                    (void)stop;
                    if ([visitedViews containsObject:v]) return;
                    [visitedViews addObject:v];
                    EeveeApplyThemeToSingleView(v);
                });

                if (w.rootViewController) {
                    NSMutableArray<UIViewController *> *allVCs = [NSMutableArray array];
                    NSHashTable<UIViewController *> *seenVCs = [NSHashTable hashTableWithOptions:NSHashTableObjectPointerPersonality];
                    collectAllVCs(w.rootViewController, allVCs, seenVCs);
                    for (UIViewController *vc in allVCs) {
                        syncVCInterfaceStyle(vc);
                        if (vc.isViewLoaded && vc.view) {
                            // Also refresh off-screen/stacked controllers (e.g. Home/Search/Library/Settings behind EeveeSettings)!
                            forEachViewExcludingOwnSubtree(vc.view, ^(UIView *v, BOOL *stop) {
                                (void)stop;
                                if ([visitedViews containsObject:v]) return;
                                [visitedViews addObject:v];
                                EeveeApplyThemeToSingleView(v);
                            });
                            objc_setAssociatedObject(vc, &kVCThemeGenKey, @(gen), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                        }
                        [vc setNeedsStatusBarAppearanceUpdate];
                    }
                }
            }
        }
        [NSNotificationCenter.defaultCenter postNotificationName:kEeveeAppearanceChangedNotification object:nil];
    };

    UIWindow *animWin = nil;
    if (animated) {
        for (UIScene *s in UIApplication.sharedApplication.connectedScenes) {
            if ([s isKindOfClass:UIWindowScene.class]) {
                for (UIWindow *w in ((UIWindowScene *)s).windows) {
                    if (w.isKeyWindow) { animWin = w; break; }
                }
                if (!animWin) animWin = ((UIWindowScene *)s).windows.firstObject;
                if (animWin) break;
            }
        }
    }

    if (animated && animWin) {
        [UIView transitionWithView:animWin
                          duration:0.25
                           options:UIViewAnimationOptionTransitionCrossDissolve | UIViewAnimationOptionAllowUserInteraction
                        animations:work
                        completion:nil];
    } else {
        work();
    }
}

static void syncSystemThemeIfChanged(BOOL animated) {
    BOOL nowLight = computeShouldUseLightTheme(EeveeGetAppearanceMode());
    BOOL wasLight = EeveeIsLightThemeActive();
    if (nowLight) markLightThemeApplied();
    if (nowLight != wasLight) {
        atomic_store_explicit(&gIsLightTheme, nowLight ? true : false, memory_order_relaxed);
        bumpThemeGeneration();
        EeveeRefreshThemeAcrossAllWindows(animated);
    }
}

#pragma mark - Runtime Swizzling & Installation

static void swizzleVoidNoArg(Class cls, SEL sel, void (^afterBlock)(id selfObj)) {
    Method m = class_getInstanceMethod(cls, sel);
    if (!m) return;
    const char *types = method_getTypeEncoding(m);
    __block IMP orig = method_getImplementation(m);
    IMP imp = imp_implementationWithBlock(^(id selfObj) {
        if (orig) ((void (*)(id, SEL))orig)(selfObj, sel);
        afterBlock(selfObj);
    });
    if (!class_addMethod(cls, sel, imp, types)) {
        orig = method_setImplementation(m, imp);
    }
}

static void swizzleVoidNoArgBefore(Class cls, SEL sel, void (^beforeBlock)(id selfObj)) {
    Method m = class_getInstanceMethod(cls, sel);
    if (!m) return;
    const char *types = method_getTypeEncoding(m);
    __block IMP orig = method_getImplementation(m);
    IMP imp = imp_implementationWithBlock(^(id selfObj) {
        beforeBlock(selfObj);
        if (orig) ((void (*)(id, SEL))orig)(selfObj, sel);
    });
    if (!class_addMethod(cls, sel, imp, types)) {
        orig = method_setImplementation(m, imp);
    }
}

static void installEncoreIconHooksIfNeeded(void) {
    if (gEncoreIconHooked) return;
    if (!gEncoreIconCls) gEncoreIconCls = NSClassFromString(@"SPTEncoreIconView");
    if (!gEncoreIconCls) return;
    gEncoreIconHooked = YES;

    SEL fgSel = NSSelectorFromString(@"setForegroundColor:");
    Method fgM = class_getInstanceMethod(gEncoreIconCls, fgSel);
    if (fgM) {
        const char *types = method_getTypeEncoding(fgM);
        __block IMP orig = method_getImplementation(fgM);
        IMP imp = imp_implementationWithBlock(^(UIView *selfObj, UIColor *color) {
            if (EeveeIsLightThemeActive() && !gThemeApplying && NSThread.isMainThread &&
                !isInsideOwnView(selfObj) && !isObjectPinned(selfObj)) {
                BOOL prot = NO;
                BOOL inTabBar = isInsideVisibleStockTabBar(selfObj);
                if (color && (selfObj.window || inTabBar) && !isInSkippedContext(selfObj, &prot) && !isOverColoredOrPhotoSurface(selfObj)) {
                    UIColor *mapped = mapLightTextToDarkForView(color, selfObj);
                    if (mapped) {
                        objc_setAssociatedObject(selfObj, &kOrigIconFgKey, color, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                        color = mapped;
                    } else {
                        objc_setAssociatedObject(selfObj, &kOrigIconFgKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                    }
                } else {
                    objc_setAssociatedObject(selfObj, &kOrigIconFgKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                }
            }
            if (orig) ((void (*)(id, SEL, UIColor *))orig)(selfObj, fgSel, color);
        });
        if (!class_addMethod(gEncoreIconCls, fgSel, imp, types)) orig = method_setImplementation(fgM, imp);
    }

    SEL actSel = NSSelectorFromString(@"setActiveForegroundColor:");
    Method actM = class_getInstanceMethod(gEncoreIconCls, actSel);
    if (actM) {
        const char *types = method_getTypeEncoding(actM);
        __block IMP orig = method_getImplementation(actM);
        IMP imp = imp_implementationWithBlock(^(UIView *selfObj, UIColor *color) {
            if (EeveeIsLightThemeActive() && !gThemeApplying && NSThread.isMainThread &&
                !isInsideOwnView(selfObj) && !isObjectPinned(selfObj)) {
                BOOL prot = NO;
                BOOL inTabBar = isInsideVisibleStockTabBar(selfObj);
                if (color && (selfObj.window || inTabBar) && !isInSkippedContext(selfObj, &prot) && !isOverColoredOrPhotoSurface(selfObj)) {
                    UIColor *mapped = mapLightTextToDarkForView(color, selfObj);
                    if (mapped) {
                        objc_setAssociatedObject(selfObj, &kOrigIconActiveFgKey, color, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                        color = mapped;
                    } else {
                        objc_setAssociatedObject(selfObj, &kOrigIconActiveFgKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                    }
                } else {
                    objc_setAssociatedObject(selfObj, &kOrigIconActiveFgKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                }
            }
            if (orig) ((void (*)(id, SEL, UIColor *))orig)(selfObj, actSel, color);
        });
        if (!class_addMethod(gEncoreIconCls, actSel, imp, types)) orig = method_setImplementation(actM, imp);
    }

    // Catch dynamic state updates (e.g. Settings quick-toggle cards & stock TabBar icons) BEFORE rendering!
    void (^syncOnUpdate)(id) = ^(id selfObj) {
        if (!EeveeIsLightThemeActive() || gThemeApplying || !NSThread.isMainThread) return;
        UIView *v = (UIView *)selfObj;
        BOOL inTabBar = isInsideVisibleStockTabBar(v);
        if ((!v.window && !inTabBar) || isInsideOwnView(v) || isObjectPinned(v)) return;
        BOOL prot = NO;
        if (isInSkippedContext(v, &prot) || isOverColoredOrPhotoSurface(v)) return;
        BOOL prev = gThemeApplying;
        gThemeApplying = YES;
        applyLightThemeToEncoreIcon(v);
        gThemeApplying = prev;
    };
    swizzleVoidNoArgBefore(gEncoreIconCls, @selector(setNeedsDisplay), syncOnUpdate);
    swizzleVoidNoArgBefore(gEncoreIconCls, @selector(layoutSubviews), syncOnUpdate);
    swizzleVoidNoArg(gEncoreIconCls, @selector(didMoveToSuperview), syncOnUpdate);
    swizzleVoidNoArg(gEncoreIconCls, @selector(didMoveToWindow), syncOnUpdate);

    // Also intercept setIsActive: & setIcon: on SPTEncoreIconView BEFORE & AFTER so icon never renders a white frame!
    {
        SEL sel = NSSelectorFromString(@"setIsActive:");
        Method m = class_getInstanceMethod(gEncoreIconCls, sel);
        if (m) {
            const char *types = method_getTypeEncoding(m);
            __block IMP orig = method_getImplementation(m);
            IMP imp = imp_implementationWithBlock(^(UIView *selfObj, BOOL active) {
                syncOnUpdate(selfObj);
                if (orig) ((void (*)(id, SEL, BOOL))orig)(selfObj, sel, active);
                syncOnUpdate(selfObj);
            });
            if (!class_addMethod(gEncoreIconCls, sel, imp, types)) orig = method_setImplementation(m, imp);
        }
    }
    {
        SEL sel = NSSelectorFromString(@"setIcon:");
        Method m = class_getInstanceMethod(gEncoreIconCls, sel);
        if (m) {
            const char *types = method_getTypeEncoding(m);
            __block IMP orig = method_getImplementation(m);
            IMP imp = imp_implementationWithBlock(^(UIView *selfObj, id icon) {
                syncOnUpdate(selfObj);
                if (orig) ((void (*)(id, SEL, id))orig)(selfObj, sel, icon);
                syncOnUpdate(selfObj);
            });
            if (!class_addMethod(gEncoreIconCls, sel, imp, types)) orig = method_setImplementation(m, imp);
        }
    }
    // Also intercept displayLayer: on SPTEncoreIconView (in case Encore.BaseView overrides displayLayer: directly)
    {
        SEL sel = @selector(displayLayer:);
        Method m = class_getInstanceMethod(gEncoreIconCls, sel);
        if (m) {
            const char *types = method_getTypeEncoding(m);
            __block IMP orig = method_getImplementation(m);
            IMP imp = imp_implementationWithBlock(^(UIView *selfObj, CALayer *layer) {
                syncOnUpdate(selfObj);
                if (orig) ((void (*)(id, SEL, CALayer *))orig)(selfObj, sel, layer);
            });
            if (!class_addMethod(gEncoreIconCls, sel, imp, types)) orig = method_setImplementation(m, imp);
        }
    }
}

static char kPendingIconSyncKey;

static void runEncoreIconsSyncInBox(UIView *box) {
    if (!box || !EeveeIsLightThemeActive() || !box.window || isInsideOwnView(box)) return;
    BOOL prev = gThemeApplying;
    gThemeApplying = YES;
    __block int checked = 0;
    forEachView(box, ^(UIView *sub, BOOL *stop) {
        if (++checked > 48) {
            *stop = YES;
            return;
        }
        if (isInsideOwnView(sub) || isObjectPinned(sub)) return;
        BOOL prot = NO;
        if (isInSkippedContext(sub, &prot) || isOverColoredOrPhotoSurface(sub)) return;
        if (gEncoreIconCls && [sub isKindOfClass:gEncoreIconCls]) {
            applyLightThemeToEncoreIcon(sub);
        }
        if ([sub.layer isKindOfClass:CAShapeLayer.class]) {
            applyLightThemeToShapeLayer((CAShapeLayer *)sub.layer, sub, NO);
        }
        if (sub.layer.sublayers.count > 0) {
            applyLightThemeToNestedNonViewLayers(sub.layer, sub, NO, NO);
        }
    });
    gThemeApplying = prev;
}

static BOOL containerHasEncoreOrShapeIcon(UIView *box) {
    if (!box) return NO;
    UIView *queue[28];
    int head = 0, tail = 0;
    queue[tail++] = box;
    while (head < tail) {
        UIView *cur = queue[head++];
        if (gEncoreIconCls && [cur isKindOfClass:gEncoreIconCls]) return YES;
        if ([cur.layer isKindOfClass:CAShapeLayer.class]) return YES;
        for (CALayer *subL in cur.layer.sublayers) {
            if ([subL isKindOfClass:CAShapeLayer.class]) return YES;
        }
        for (UIView *sub in cur.subviews) {
            if (tail >= 28) return NO;
            queue[tail++] = sub;
        }
    }
    return NO;
}

static void scheduleSiblingEncoreIconsSync(UIView *label) {
    if (!label || !EeveeIsLightThemeActive() || !NSThread.isMainThread) return;
    if (!gEncoreIconCls) gEncoreIconCls = NSClassFromString(@"SPTEncoreIconView");
    if (!gEncoreIconCls) return;
    // Walk up up to 4 levels (stopping at TableViewCell / CollectionViewCell / Encore.Box) to reach sibling SPTEncoreIconView
    UIView *container = label.superview;
    for (int up = 0; container && up < 3; up++) {
        if ([container isKindOfClass:UITableViewCell.class] ||
            [container isKindOfClass:UICollectionViewCell.class]) {
            break;
        }
        if (getClassFlags(container.class) & EeveeClsFlagEncore3Box) {
            break;
        }
        UIView *next = container.superview;
        if (!next || [next isKindOfClass:UIScrollView.class] || [next isKindOfClass:UIWindow.class]) {
            break;
        }
        container = next;
    }
    if (!container || !container.window) return;
    if (objc_getAssociatedObject(container, &kPendingIconSyncKey) != nil) return;
    if (!containerHasEncoreOrShapeIcon(container)) return;
    objc_setAssociatedObject(container, &kPendingIconSyncKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    __weak UIView *weakContainer = container;
    dispatch_async(dispatch_get_main_queue(), ^{
        UIView *box = weakContainer;
        if (!box) return;
        objc_setAssociatedObject(box, &kPendingIconSyncKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        runEncoreIconsSyncInBox(box);
    });
}

static UIView * _Nullable enclosingPromoCardRootForResync(UIView *view) {
    if (!view || !view.window || isInsideOwnView(view) ||
        isInsideNowPlayingBar(view) || isInsideVisibleStockTabBar(view) || isInsideSheetContainer(view)) {
        return nil;
    }
    BOOL prot = NO;
    if (isInSkippedContext(view, &prot)) return nil;
    CGFloat winH = view.window.bounds.size.height;
    UIView *fallback = nil;
    UIView *cur = view;
    for (int depth = 0; cur && depth < 14; depth++) {
        if ([cur isKindOfClass:UIScrollView.class] ||
            [cur isKindOfClass:UITableView.class] ||
            [cur isKindOfClass:UICollectionView.class] ||
            [cur isKindOfClass:UIWindow.class]) {
            break;
        }
        CGSize cs = cur.bounds.size;
        if (cs.width >= 68.0 && cs.height >= 26.0 && cs.height < winH * 0.52) {
            if (!fallback) fallback = cur;
            if (cs.width >= 200.0 && cs.height >= 110.0) {
                fallback = cur;
            }
        }
        if ([cur isKindOfClass:UICollectionViewCell.class] || [cur isKindOfClass:UITableViewCell.class]) {
            if (cs.height < winH * 0.52) {
                return cur;
            }
            break;
        }
        cur = cur.superview;
    }
    return fallback;
}

static BOOL cellHasDarkOrColoredPromoSurface(UICollectionViewCell *cell) {
    if (!cell || cell.hidden || cell.alpha < 0.2) return NO;
    CGSize cs = cell.bounds.size;
    if (viewHasHighSatBg(cell) || viewHasPreservedDarkBg(cell) ||
        sampleRenderedLayerContentsIsDarkOrTinted(cell, NO)) {
        return YES;
    }
    if (cell.backgroundView && subtreeHasDarkOrColoredCardBg(cell.backgroundView, cs, 0)) {
        return YES;
    }
    UIView *cv = cell.contentView;
    if (!cv) return NO;
    if (viewHasHighSatBg(cv) || viewHasPreservedDarkBg(cv) ||
        sampleRenderedLayerContentsIsDarkOrTinted(cv, NO)) {
        return YES;
    }
    for (UIView *sub in cv.subviews) {
        if (isInsideOwnView(sub) || sub.hidden || sub.alpha < 0.2) continue;
        CGSize ss = sub.bounds.size;
        if (ss.width < cs.width * 0.75 || ss.height < cs.height * 0.70) continue;
        if (viewHasHighSatBg(sub) || viewHasPreservedDarkBg(sub) ||
            sampleRenderedLayerContentsIsDarkOrTinted(sub, NO) ||
            subtreeHasFullBleedPhoto(sub, cs, 0)) {
            return YES;
        }
        // Check one more level down for card wrapper -> background sibling view
        for (UIView *grand in sub.subviews) {
            if (isInsideOwnView(grand) || grand.hidden || grand.alpha < 0.2) continue;
            CGSize gs = grand.bounds.size;
            if (gs.width < ss.width * 0.75 || gs.height < ss.height * 0.70) continue;
            if (subtreeHasDarkOrColoredCardBg(grand, ss, 0) || subtreeHasFullBleedPhoto(grand, ss, 0)) {
                return YES;
            }
        }
    }
    return NO;
}

static void schedulePromoCardSubtreeResync(UIView * _Nullable view) {
    if (!view || !EeveeIsLightThemeActive() || !NSThread.isMainThread) return;
    UIView *cardRoot = enclosingPromoCardRootForResync(view);
    if (!cardRoot) return;
    if (objc_getAssociatedObject(cardRoot, &kPendingCardResyncKey) != nil) return;
    objc_setAssociatedObject(cardRoot, &kPendingCardResyncKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    __weak UIView *weakRoot = cardRoot;
    dispatch_async(dispatch_get_main_queue(), ^{
        UIView *root = weakRoot;
        if (!root) return;
        objc_setAssociatedObject(root, &kPendingCardResyncKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        if (!root.window || !EeveeIsLightThemeActive() || isInsideOwnView(root)) return;
        BOOL prot = NO;
        if (isInSkippedContext(root, &prot)) return;
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        EeveeApplyThemeToSubtree(root);
        [CATransaction commit];
    });
}

static void scheduleChipSubtreeResync(UIView * _Nullable view) {
    if (!view || !view.window || !EeveeIsLightThemeActive() || !NSThread.isMainThread) return;
    if (isInsideOwnView(view) || isInsideNowPlayingBar(view) ||
        isInsideVisibleStockTabBar(view) || isInsideSheetContainer(view)) {
        return;
    }
    UIView *chipRoot = view;
    UIView *cur = view.superview;
    for (int d = 0; cur && d < 5; d++) {
        if ([cur isKindOfClass:UIScrollView.class] || [cur isKindOfClass:UIWindow.class]) break;
        CGSize cs = cur.bounds.size;
        if (cs.width >= 24.0 && cs.width <= 260.0 && cs.height >= 24.0 && cs.height <= 60.0) {
            chipRoot = cur;
        }
        if ([cur isKindOfClass:UICollectionViewCell.class] || [cur isKindOfClass:UITableViewCell.class]) {
            if (cs.height > 0.0 && cs.height <= 64.0) chipRoot = cur;
            break;
        }
        cur = cur.superview;
    }
    if (objc_getAssociatedObject(chipRoot, &kPendingChipResyncKey) != nil) return;
    objc_setAssociatedObject(chipRoot, &kPendingChipResyncKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    __weak UIView *weakRoot = chipRoot;
    dispatch_async(dispatch_get_main_queue(), ^{
        UIView *root = weakRoot;
        if (!root) return;
        objc_setAssociatedObject(root, &kPendingChipResyncKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        if (!root.window || !EeveeIsLightThemeActive() || isInsideOwnView(root)) return;
        BOOL prot = NO;
        if (isInSkippedContext(root, &prot)) return;
        invalidateFrameSurfaceCache();
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        EeveeApplyThemeToSubtree(root);
        [CATransaction commit];
    });
}

static char kPendingStockTabSyncKey;
static BOOL gStockTabBarHooked = NO;

static void scheduleStockTabBarResync(UIView *stockBar) {
    if (!stockBar || !EeveeIsLightThemeActive() || !NSThread.isMainThread) return;
    if (stockTabBarHasGlassOverlay(stockBar)) return;
    if (objc_getAssociatedObject(stockBar, &kPendingStockTabSyncKey) != nil) return;
    objc_setAssociatedObject(stockBar, &kPendingStockTabSyncKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    __weak UIView *weakBar = stockBar;
    // Single next-runloop idempotent pass (no multi-timer bombardment that re-triggers Lottie icon flicker!)
    dispatch_async(dispatch_get_main_queue(), ^{
        UIView *bar = weakBar;
        if (!bar) return;
        objc_setAssociatedObject(bar, &kPendingStockTabSyncKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        if (!bar.window || !EeveeIsLightThemeActive() || stockTabBarHasGlassOverlay(bar)) return;
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        EeveeApplyThemeToSubtree(bar);
        [CATransaction commit];
    });
}

static void installStockTabBarInteractionHookIfNeeded(void) {
    if (gStockTabBarHooked) return;
    Class tabBarCls = NSClassFromString(@"_TtC23NavigationUI_TabBarImpl10TabBarView");
    if (!tabBarCls) return;
    gStockTabBarHooked = YES;
    // 1. Synchronous pre-render pass inside layoutSubviews so frame 0 at cold launch is already dark (zero white flash!).
    swizzleVoidNoArg(tabBarCls, @selector(layoutSubviews), ^(id selfObj) {
        UIView *bar = (UIView *)selfObj;
        if (!EeveeIsLightThemeActive() || gThemeApplying || !NSThread.isMainThread) return;
        if (stockTabBarHasGlassOverlay(bar)) return;
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        EeveeApplyThemeToSubtree(bar);
        [CATransaction commit];
    });
    // 2. Single lightweight next-runloop resync on tap
    SEL sel = @selector(hitTest:withEvent:);
    Method m = class_getInstanceMethod(tabBarCls, sel);
    if (m) {
        const char *types = method_getTypeEncoding(m);
        __block IMP orig = method_getImplementation(m);
        IMP imp = imp_implementationWithBlock(^UIView *(UIView *selfObj, CGPoint point, UIEvent *event) {
            UIView *hit = orig ? ((UIView *(*)(id, SEL, CGPoint, UIEvent *))orig)(selfObj, sel, point, event) : nil;
            if (hit && event && event.type == UIEventTypeTouches &&
                EeveeIsLightThemeActive() && NSThread.isMainThread && !stockTabBarHasGlassOverlay(selfObj)) {
                scheduleStockTabBarResync(selfObj);
            }
            return hit;
        });
        if (!class_addMethod(tabBarCls, sel, imp, types)) orig = method_setImplementation(m, imp);
    }
}

static void installKeyboardAppearanceHooksOnClass(Class cls, BOOL checkViewContext) {
    if (!cls) return;
    // Getter: keyboardAppearance (bidirectional: Light in Light mode, Dark in Dark mode even if system is Light)
    {
        SEL sel = @selector(keyboardAppearance);
        Method m = class_getInstanceMethod(cls, sel);
        if (m) {
            const char *types = method_getTypeEncoding(m);
            __block IMP orig = method_getImplementation(m);
            IMP imp = imp_implementationWithBlock(^UIKeyboardAppearance(id selfObj) {
                UIKeyboardAppearance res = orig ? ((UIKeyboardAppearance (*)(id, SEL))orig)(selfObj, sel) : UIKeyboardAppearanceDefault;
                BOOL isLight = EeveeIsLightThemeActive();
                if (checkViewContext && [selfObj isKindOfClass:UIView.class]) {
                    UIView *v = (UIView *)selfObj;
                    BOOL prot = NO;
                    if (isInsideOwnView(v) || (NSThread.isMainThread && isInSkippedContext(v, &prot))) {
                        return res;
                    }
                }
                if (isLight) {
                    if (res == UIKeyboardAppearanceDark || res == UIKeyboardAppearanceDefault) {
                        return UIKeyboardAppearanceLight;
                    }
                } else {
                    if (res == UIKeyboardAppearanceLight || res == UIKeyboardAppearanceDefault) {
                        return UIKeyboardAppearanceDark;
                    }
                }
                return res;
            });
            if (!class_addMethod(cls, sel, imp, types)) orig = method_setImplementation(m, imp);
        }
    }
    // Setter: setKeyboardAppearance:
    {
        SEL sel = @selector(setKeyboardAppearance:);
        Method m = class_getInstanceMethod(cls, sel);
        if (m) {
            const char *types = method_getTypeEncoding(m);
            __block IMP orig = method_getImplementation(m);
            IMP imp = imp_implementationWithBlock(^(id selfObj, UIKeyboardAppearance appearance) {
                if (!gThemeApplying) {
                    BOOL allow = YES;
                    if (checkViewContext && [selfObj isKindOfClass:UIView.class]) {
                        UIView *v = (UIView *)selfObj;
                        BOOL prot = NO;
                        if (isInsideOwnView(v) || (NSThread.isMainThread && isInSkippedContext(v, &prot))) {
                            allow = NO;
                        }
                    }
                    if (allow) {
                        BOOL isLight = EeveeIsLightThemeActive();
                        if (isLight && (appearance == UIKeyboardAppearanceDark || appearance == UIKeyboardAppearanceDefault)) {
                            appearance = UIKeyboardAppearanceLight;
                        } else if (!isLight && (appearance == UIKeyboardAppearanceLight || appearance == UIKeyboardAppearanceDefault)) {
                            appearance = UIKeyboardAppearanceDark;
                        }
                    }
                }
                if (orig) ((void (*)(id, SEL, UIKeyboardAppearance))orig)(selfObj, sel, appearance);
            });
            if (!class_addMethod(cls, sel, imp, types)) orig = method_setImplementation(m, imp);
        }
    }
}

static void installTextInputColorHooks(void) {
    // UITextField.setTextColor:
    {
        SEL sel = @selector(setTextColor:);
        Method m = class_getInstanceMethod(UITextField.class, sel);
        if (m) {
            const char *types = method_getTypeEncoding(m);
            __block IMP orig = method_getImplementation(m);
            IMP imp = imp_implementationWithBlock(^(UITextField *selfObj, UIColor *color) {
                if (EeveeIsLightThemeActive() && !gThemeApplying && NSThread.isMainThread && color && !isInsideOwnView(selfObj)) {
                    BOOL prot = NO;
                    if (!isInSkippedContext(selfObj, &prot)) {
                        UIColor *mapped = mapLightTextToDarkForView(color, selfObj);
                        if (mapped) {
                            objc_setAssociatedObject(selfObj, &kOrigTextColorKey, color, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                            color = mapped;
                        }
                    }
                }
                if (orig) ((void (*)(id, SEL, UIColor *))orig)(selfObj, sel, color);
            });
            if (!class_addMethod(UITextField.class, sel, imp, types)) orig = method_setImplementation(m, imp);
        }
    }
    // UITextField.setAttributedText:
    {
        SEL sel = @selector(setAttributedText:);
        Method m = class_getInstanceMethod(UITextField.class, sel);
        if (m) {
            const char *types = method_getTypeEncoding(m);
            __block IMP orig = method_getImplementation(m);
            IMP imp = imp_implementationWithBlock(^(UITextField *selfObj, NSAttributedString *attr) {
                if (EeveeIsLightThemeActive() && !gThemeApplying && NSThread.isMainThread && attr.length > 0 && !isInsideOwnView(selfObj)) {
                    BOOL prot = NO;
                    if (!isInSkippedContext(selfObj, &prot)) {
                        NSAttributedString *mapped = mapAttributedTextToLightForView(attr, selfObj);
                        if (mapped) attr = mapped;
                    }
                }
                if (orig) ((void (*)(id, SEL, NSAttributedString *))orig)(selfObj, sel, attr);
            });
            if (!class_addMethod(UITextField.class, sel, imp, types)) orig = method_setImplementation(m, imp);
        }
    }
    // UITextField.setDefaultTextAttributes:
    {
        SEL sel = @selector(setDefaultTextAttributes:);
        Method m = class_getInstanceMethod(UITextField.class, sel);
        if (m) {
            const char *types = method_getTypeEncoding(m);
            __block IMP orig = method_getImplementation(m);
            IMP imp = imp_implementationWithBlock(^(UITextField *selfObj, NSDictionary<NSAttributedStringKey, id> *attrs) {
                if (EeveeIsLightThemeActive() && !gThemeApplying && NSThread.isMainThread && attrs.count > 0 && !isInsideOwnView(selfObj)) {
                    BOOL prot = NO;
                    if (!isInSkippedContext(selfObj, &prot)) {
                        NSDictionary *mapped = mapTextAttributesToLightForView(attrs, selfObj);
                        if (mapped) {
                            objc_setAssociatedObject(selfObj, &kOrigDefaultTextAttrsKey, [attrs copy], OBJC_ASSOCIATION_COPY_NONATOMIC);
                            attrs = mapped;
                        }
                    }
                }
                if (orig) ((void (*)(id, SEL, NSDictionary *))orig)(selfObj, sel, attrs);
            });
            if (!class_addMethod(UITextField.class, sel, imp, types)) orig = method_setImplementation(m, imp);
        }
    }
    // UITextField.setTypingAttributes:
    {
        SEL sel = @selector(setTypingAttributes:);
        Method m = class_getInstanceMethod(UITextField.class, sel);
        if (m) {
            const char *types = method_getTypeEncoding(m);
            __block IMP orig = method_getImplementation(m);
            IMP imp = imp_implementationWithBlock(^(UITextField *selfObj, NSDictionary<NSAttributedStringKey, id> *attrs) {
                if (EeveeIsLightThemeActive() && !gThemeApplying && NSThread.isMainThread && attrs.count > 0 && !isInsideOwnView(selfObj)) {
                    BOOL prot = NO;
                    if (!isInSkippedContext(selfObj, &prot)) {
                        NSDictionary *mapped = mapTextAttributesToLightForView(attrs, selfObj);
                        if (mapped) {
                            objc_setAssociatedObject(selfObj, &kOrigTypingAttrsKey, [attrs copy], OBJC_ASSOCIATION_COPY_NONATOMIC);
                            attrs = mapped;
                        }
                    }
                }
                if (orig) ((void (*)(id, SEL, NSDictionary *))orig)(selfObj, sel, attrs);
            });
            if (!class_addMethod(UITextField.class, sel, imp, types)) orig = method_setImplementation(m, imp);
        }
    }
    // UITextField.setText: (guard against programmatic query updates resetting text color to white)
    {
        SEL sel = @selector(setText:);
        Method m = class_getInstanceMethod(UITextField.class, sel);
        if (m) {
            const char *types = method_getTypeEncoding(m);
            __block IMP orig = method_getImplementation(m);
            IMP imp = imp_implementationWithBlock(^(UITextField *selfObj, NSString *text) {
                if (orig) ((void (*)(id, SEL, NSString *))orig)(selfObj, sel, text);
                if (EeveeIsLightThemeActive() && !gThemeApplying && NSThread.isMainThread && !isInsideOwnView(selfObj)) {
                    BOOL prot = NO;
                    if (!isInSkippedContext(selfObj, &prot)) {
                        BOOL prev = gThemeApplying;
                        gThemeApplying = YES;
                        applyLightTextAttributesOnTextField(selfObj);
                        gThemeApplying = prev;
                    }
                }
            });
            if (!class_addMethod(UITextField.class, sel, imp, types)) orig = method_setImplementation(m, imp);
        }
    }
    // UITextField.resignFirstResponder (re-sync non-editing search field text after pressing Search key)
    {
        SEL sel = @selector(resignFirstResponder);
        Method m = class_getInstanceMethod(UITextField.class, sel);
        if (m) {
            const char *types = method_getTypeEncoding(m);
            __block IMP orig = method_getImplementation(m);
            IMP imp = imp_implementationWithBlock(^BOOL(UITextField *selfObj) {
                BOOL res = orig ? ((BOOL (*)(id, SEL))orig)(selfObj, sel) : YES;
                if (EeveeIsLightThemeActive() && !gThemeApplying && NSThread.isMainThread && !isInsideOwnView(selfObj)) {
                    BOOL prot = NO;
                    if (!isInSkippedContext(selfObj, &prot)) {
                        BOOL prev = gThemeApplying;
                        gThemeApplying = YES;
                        applyLightTextAttributesOnTextField(selfObj);
                        gThemeApplying = prev;
                        __weak UITextField *weakTF = selfObj;
                        dispatch_async(dispatch_get_main_queue(), ^{
                            UITextField *tf = weakTF;
                            if (!tf || !tf.window || !EeveeIsLightThemeActive()) return;
                            BOOL p2 = NO;
                            if (isInSkippedContext(tf, &p2)) return;
                            EeveeApplyThemeToSubtree(tf);
                        });
                    }
                }
                return res;
            });
            if (!class_addMethod(UITextField.class, sel, imp, types)) orig = method_setImplementation(m, imp);
        }
    }
    // UITextView.setTextColor:
    {
        SEL sel = @selector(setTextColor:);
        Method m = class_getInstanceMethod(UITextView.class, sel);
        if (m) {
            const char *types = method_getTypeEncoding(m);
            __block IMP orig = method_getImplementation(m);
            IMP imp = imp_implementationWithBlock(^(UITextView *selfObj, UIColor *color) {
                if (EeveeIsLightThemeActive() && !gThemeApplying && NSThread.isMainThread && color && !isInsideOwnView(selfObj)) {
                    BOOL prot = NO;
                    if (!isInSkippedContext(selfObj, &prot)) {
                        UIColor *mapped = mapLightTextToDarkForView(color, selfObj);
                        if (mapped) {
                            objc_setAssociatedObject(selfObj, &kOrigTextColorKey, color, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                            color = mapped;
                        }
                    }
                }
                if (orig) ((void (*)(id, SEL, UIColor *))orig)(selfObj, sel, color);
            });
            if (!class_addMethod(UITextView.class, sel, imp, types)) orig = method_setImplementation(m, imp);
        }
    }
    // UITextView.setAttributedText:
    {
        SEL sel = @selector(setAttributedText:);
        Method m = class_getInstanceMethod(UITextView.class, sel);
        if (m) {
            const char *types = method_getTypeEncoding(m);
            __block IMP orig = method_getImplementation(m);
            IMP imp = imp_implementationWithBlock(^(UITextView *selfObj, NSAttributedString *attr) {
                if (EeveeIsLightThemeActive() && !gThemeApplying && NSThread.isMainThread && attr.length > 0 && !isInsideOwnView(selfObj)) {
                    BOOL prot = NO;
                    if (!isInSkippedContext(selfObj, &prot)) {
                        NSAttributedString *mapped = mapAttributedTextToLightForView(attr, selfObj);
                        if (mapped) attr = mapped;
                    }
                }
                if (orig) ((void (*)(id, SEL, NSAttributedString *))orig)(selfObj, sel, attr);
            });
            if (!class_addMethod(UITextView.class, sel, imp, types)) orig = method_setImplementation(m, imp);
        }
    }
    // UITextView.setTypingAttributes:
    {
        SEL sel = @selector(setTypingAttributes:);
        Method m = class_getInstanceMethod(UITextView.class, sel);
        if (m) {
            const char *types = method_getTypeEncoding(m);
            __block IMP orig = method_getImplementation(m);
            IMP imp = imp_implementationWithBlock(^(UITextView *selfObj, NSDictionary<NSAttributedStringKey, id> *attrs) {
                if (EeveeIsLightThemeActive() && !gThemeApplying && NSThread.isMainThread && attrs.count > 0 && !isInsideOwnView(selfObj)) {
                    BOOL prot = NO;
                    if (!isInSkippedContext(selfObj, &prot)) {
                        NSDictionary *mapped = mapTextAttributesToLightForView(attrs, selfObj);
                        if (mapped) {
                            objc_setAssociatedObject(selfObj, &kOrigTypingAttrsKey, [attrs copy], OBJC_ASSOCIATION_COPY_NONATOMIC);
                            attrs = mapped;
                        }
                    }
                }
                if (orig) ((void (*)(id, SEL, NSDictionary *))orig)(selfObj, sel, attrs);
            });
            if (!class_addMethod(UITextView.class, sel, imp, types)) orig = method_setImplementation(m, imp);
        }
    }
}

static void installAdaptiveThemeHooksOnce(void) {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        gEncoreIconCls = NSClassFromString(@"SPTEncoreIconView");

        // 1. UILabel.setTextColor:
        {
            SEL sel = @selector(setTextColor:);
            Method m = class_getInstanceMethod(UILabel.class, sel);
            if (m) {
                const char *types = method_getTypeEncoding(m);
                __block IMP orig = method_getImplementation(m);
                IMP imp = imp_implementationWithBlock(^(UILabel *selfObj, UIColor *color) {
                    if (EeveeIsLightThemeActive() && !gThemeApplying && NSThread.isMainThread) {
                        if (color && colorPotentiallyNeedsLightTextMap(color)) {
                            if (!isObjectPinned(selfObj) && (selfObj.window || isInsideVisibleStockTabBar(selfObj)) && !isInsideOwnView(selfObj)) {
                                BOOL prot = NO;
                                if (!isInSkippedContext(selfObj, &prot) && !isOverColoredOrPhotoSurface(selfObj)) {
                                    UIColor *mapped = mapLightTextToDarkForView(color, selfObj);
                                    if (mapped) {
                                        UIColor *origColor = color;
                                        objc_setAssociatedObject(selfObj, &kOrigTextColorKey, origColor, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                                        if (isInsideNowPlayingBar(selfObj)) {
                                            if (!isPrimaryNowPlayingTextColor(origColor)) {
                                                mapped = [UIColor colorWithWhite:0.26 alpha:0.92];
                                            }
                                            BOOL prev = gThemeApplying;
                                            gThemeApplying = YES;
                                            applyLightFontToNowPlayingLabel(selfObj, origColor);
                                            gThemeApplying = prev;
                                        }
                                        color = mapped;
                                        if (!isInsideVisibleStockTabBar(selfObj)) {
                                            scheduleSiblingEncoreIconsSync(selfObj);
                                        }
                                    } else {
                                        clearAssociatedObjectIfPresent(selfObj, &kOrigTextColorKey);
                                    }
                                } else {
                                    clearAssociatedObjectIfPresent(selfObj, &kOrigTextColorKey);
                                }
                            } else {
                                clearAssociatedObjectIfPresent(selfObj, &kOrigTextColorKey);
                            }
                        } else {
                            clearAssociatedObjectIfPresent(selfObj, &kOrigTextColorKey);
                        }
                    }
                    if (orig) ((void (*)(id, SEL, UIColor *))orig)(selfObj, sel, color);
                });
                if (!class_addMethod(UILabel.class, sel, imp, types)) orig = method_setImplementation(m, imp);
            }
        }

        // 1B. UILabel.setFont: (enhance mini player title/artist legibility in Light mode, restored losslessly in Dark mode)
        {
            SEL sel = @selector(setFont:);
            Method m = class_getInstanceMethod(UILabel.class, sel);
            if (m) {
                const char *types = method_getTypeEncoding(m);
                __block IMP orig = method_getImplementation(m);
                IMP imp = imp_implementationWithBlock(^(UILabel *selfObj, UIFont *font) {
                    if (!gThemeApplying) {
                        if (EeveeIsLightThemeActive()) {
                            if (font && NSThread.isMainThread && selfObj.window &&
                                !isObjectPinned(selfObj) && isInsideNowPlayingBar(selfObj) &&
                                !isInsideOwnView(selfObj) && !attributedStringHasExplicitFont(selfObj.attributedText)) {
                                BOOL prot = NO;
                                if (!isInSkippedContext(selfObj, &prot) && !isOverColoredOrPhotoSurface(selfObj)) {
                                    UIColor *origTC = objc_getAssociatedObject(selfObj, &kOrigTextColorKey) ?: selfObj.textColor;
                                    UIFont *boldFont = mappedLightNowPlayingFont(font, isPrimaryNowPlayingTextColor(origTC));
                                    if (boldFont) {
                                        objc_setAssociatedObject(selfObj, &kOrigFontKey, font, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                                        font = boldFont;
                                    }
                                }
                            }
                        } else if (atomic_load_explicit(&gHasEverAppliedLightTheme, memory_order_relaxed) && NSThread.isMainThread) {
                            clearAssociatedObjectIfPresent(selfObj, &kOrigFontKey);
                        }
                    }
                    if (orig) ((void (*)(id, SEL, UIFont *))orig)(selfObj, sel, font);
                });
                if (!class_addMethod(UILabel.class, sel, imp, types)) orig = method_setImplementation(m, imp);
            }
        }

        // 2. UILabel.setAttributedText:
        {
            SEL sel = @selector(setAttributedText:);
            Method m = class_getInstanceMethod(UILabel.class, sel);
            if (m) {
                const char *types = method_getTypeEncoding(m);
                __block IMP orig = method_getImplementation(m);
                IMP imp = imp_implementationWithBlock(^(UILabel *selfObj, NSAttributedString *attr) {
                    if (!gThemeApplying) {
                        if (EeveeIsLightThemeActive()) {
                            if (NSThread.isMainThread) {
                                if (attr.length > 0 && !isObjectPinned(selfObj) &&
                                    (selfObj.window || isInsideVisibleStockTabBar(selfObj)) && !isInsideOwnView(selfObj)) {
                                    BOOL prot = NO;
                                    if (!isInSkippedContext(selfObj, &prot) && !isOverColoredOrPhotoSurface(selfObj)) {
                                        NSAttributedString *mapped = mapAttributedTextToLightForView(attr, selfObj);
                                        if (mapped) {
                                            objc_setAssociatedObject(selfObj, &kOrigAttrTextKey, [attr copy], OBJC_ASSOCIATION_COPY_NONATOMIC);
                                            attr = mapped;
                                            if (!isInsideVisibleStockTabBar(selfObj)) {
                                                scheduleSiblingEncoreIconsSync(selfObj);
                                            }
                                        } else {
                                            clearAssociatedObjectIfPresent(selfObj, &kOrigAttrTextKey);
                                            clearAssociatedObjectIfPresent(selfObj, &kOrigTextColorKey);
                                        }
                                    } else {
                                        clearAssociatedObjectIfPresent(selfObj, &kOrigAttrTextKey);
                                    }
                                } else {
                                    clearAssociatedObjectIfPresent(selfObj, &kOrigAttrTextKey);
                                }
                            }
                        } else if (atomic_load_explicit(&gHasEverAppliedLightTheme, memory_order_relaxed) && NSThread.isMainThread) {
                            clearAssociatedObjectIfPresent(selfObj, &kOrigAttrTextKey);
                        }
                    }
                    if (orig) ((void (*)(id, SEL, NSAttributedString *))orig)(selfObj, sel, attr);
                });
                if (!class_addMethod(UILabel.class, sel, imp, types)) orig = method_setImplementation(m, imp);
            }
        }

        // 3. UIView.setTintColor:
        {
            SEL sel = @selector(setTintColor:);
            Method m = class_getInstanceMethod(UIView.class, sel);
            if (m) {
                const char *types = method_getTypeEncoding(m);
                __block IMP orig = method_getImplementation(m);
                IMP imp = imp_implementationWithBlock(^(UIView *selfObj, UIColor *color) {
                    if (EeveeIsLightThemeActive() && !gThemeApplying && NSThread.isMainThread) {
                        if (!color) {
                            clearAssociatedObjectIfPresent(selfObj, &kOrigTintColorKey);
                        } else if (!colorPotentiallyNeedsLightTextMap(color)) {
                            BOOL mappedChipTint = NO;
                            if ([selfObj isKindOfClass:UIImageView.class] && selfObj.window && !isInsideOwnView(selfObj)) {
                                UIImage *curImg = ((UIImageView *)selfObj).image;
                                if (curImg && curImg.renderingMode == UIImageRenderingModeAlwaysTemplate &&
                                    looksLikeStandaloneLightPageChip(selfObj, selfObj.bounds.size)) {
                                    CGFloat tr = 0, tg = 0, tb = 0, ta = 0;
                                    if (isColorVisible(color, &tr, &tg, &tb, &ta) &&
                                        (MAX(tr, MAX(tg, tb)) - MIN(tr, MIN(tg, tb))) <= 0.09) {
                                        CGFloat luma = 0.299 * tr + 0.587 * tg + 0.114 * tb;
                                        if (luma <= 0.78 || luma >= 0.88) {
                                            objc_setAssociatedObject(selfObj, &kOrigTintColorKey, color, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                                            color = (luma >= 0.88)
                                                ? [UIColor colorWithRed:0.855 green:0.855 blue:0.882 alpha:1.0]
                                                : [UIColor colorWithRed:0.922 green:0.922 blue:0.945 alpha:1.0];
                                            mappedChipTint = YES;
                                        }
                                    }
                                }
                            }
                            if (!mappedChipTint) {
                                clearAssociatedObjectIfPresent(selfObj, &kOrigTintColorKey);
                            }
                        } else if ((selfObj.window || isInsideVisibleStockTabBar(selfObj)) &&
                                   !isInsideOwnView(selfObj) &&
                                   ([selfObj isKindOfClass:UIImageView.class] ||
                                    [selfObj isKindOfClass:UIButton.class] ||
                                    [selfObj isKindOfClass:UIControl.class] ||
                                    isInsideVisibleStockTabBar(selfObj) ||
                                    isInsideNowPlayingBar(selfObj))) {
                            BOOL prot = NO;
                            BOOL isWideBgTarget = (!isInsideNowPlayingBar(selfObj) &&
                                                   (selfObj.bounds.size.width > 60.0 || selfObj.bounds.size.height > 60.0));
                            BOOL isChipBgImage = NO;
                            if ([selfObj isKindOfClass:UIImageView.class]) {
                                UIImage *curImg = ((UIImageView *)selfObj).image;
                                if (curImg && !UIEdgeInsetsEqualToEdgeInsets(curImg.capInsets, UIEdgeInsetsZero)) {
                                    isWideBgTarget = YES;
                                }
                                if (curImg && curImg.renderingMode == UIImageRenderingModeAlwaysTemplate &&
                                    looksLikeStandaloneLightPageChip(selfObj, selfObj.bounds.size)) {
                                    isChipBgImage = YES;
                                }
                            } else if ([selfObj isKindOfClass:UIButton.class] && viewContainsLabel(selfObj)) {
                                isWideBgTarget = YES;
                            }
                            if (isChipBgImage && !isInSkippedContext(selfObj, &prot)) {
                                CGFloat tr = 0, tg = 0, tb = 0, ta = 0;
                                if (isColorVisible(color, &tr, &tg, &tb, &ta) &&
                                    (MAX(tr, MAX(tg, tb)) - MIN(tr, MIN(tg, tb))) <= 0.09) {
                                    CGFloat luma = 0.299 * tr + 0.587 * tg + 0.114 * tb;
                                    objc_setAssociatedObject(selfObj, &kOrigTintColorKey, color, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                                    color = (luma >= 0.88)
                                        ? [UIColor colorWithRed:0.855 green:0.855 blue:0.882 alpha:1.0]
                                        : [UIColor colorWithRed:0.922 green:0.922 blue:0.945 alpha:1.0];
                                }
                            } else if (!isWideBgTarget && !isInSkippedContext(selfObj, &prot) && !isOverColoredOrPhotoSurface(selfObj)) {
                                UIColor *mapped = mapLightTextToDarkForView(color, selfObj);
                                if (mapped) {
                                    objc_setAssociatedObject(selfObj, &kOrigTintColorKey, color, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                                    color = mapped;
                                } else {
                                    clearAssociatedObjectIfPresent(selfObj, &kOrigTintColorKey);
                                }
                            } else {
                                clearAssociatedObjectIfPresent(selfObj, &kOrigTintColorKey);
                            }
                        } else {
                            clearAssociatedObjectIfPresent(selfObj, &kOrigTintColorKey);
                        }
                    }
                    if (orig) ((void (*)(id, SEL, UIColor *))orig)(selfObj, sel, color);
                });
                if (!class_addMethod(UIView.class, sel, imp, types)) orig = method_setImplementation(m, imp);
            }
        }

        // 4. UIButton.setTitleColor:forState:
        {
            SEL sel = @selector(setTitleColor:forState:);
            Method m = class_getInstanceMethod(UIButton.class, sel);
            if (m) {
                const char *types = method_getTypeEncoding(m);
                __block IMP orig = method_getImplementation(m);
                IMP imp = imp_implementationWithBlock(^(UIButton *selfObj, UIColor *color, UIControlState state) {
                    if (EeveeIsLightThemeActive() && !gThemeApplying && NSThread.isMainThread) {
                        if (color && colorPotentiallyNeedsLightTextMap(color) && selfObj.window && !isInsideOwnView(selfObj)) {
                            BOOL prot = NO;
                            if (!isInSkippedContext(selfObj, &prot) && !isOverColoredOrPhotoSurface(selfObj)) {
                                UIColor *mapped = mapLightTextToDarkForView(color, selfObj);
                                if (mapped) {
                                    if (state == UIControlStateNormal) {
                                        objc_setAssociatedObject(selfObj, &kOrigBtnTitleColorKey, color, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                                    }
                                    color = mapped;
                                } else if (state == UIControlStateNormal) {
                                    clearAssociatedObjectIfPresent(selfObj, &kOrigBtnTitleColorKey);
                                }
                            } else if (state == UIControlStateNormal) {
                                clearAssociatedObjectIfPresent(selfObj, &kOrigBtnTitleColorKey);
                            }
                        } else if (state == UIControlStateNormal) {
                            clearAssociatedObjectIfPresent(selfObj, &kOrigBtnTitleColorKey);
                        }
                    }
                    if (orig) ((void (*)(id, SEL, UIColor *, UIControlState))orig)(selfObj, sel, color, state);
                });
                if (!class_addMethod(UIButton.class, sel, imp, types)) orig = method_setImplementation(m, imp);
            }
        }

        // 5. UIImageView.setImage:
        {
            SEL sel = @selector(setImage:);
            Method m = class_getInstanceMethod(UIImageView.class, sel);
            if (m) {
                const char *types = method_getTypeEncoding(m);
                __block IMP orig = method_getImplementation(m);
                IMP imp = imp_implementationWithBlock(^(UIImageView *selfObj, UIImage *img) {
                    BOOL convertedToDark = NO;
                    BOOL lightActive = EeveeIsLightThemeActive();
                    if (lightActive && !gThemeApplying && img && NSThread.isMainThread && selfObj.window) {
                        CGSize imSz = img.size;
                        BOOL noCaps = UIEdgeInsetsEqualToEdgeInsets(img.capInsets, UIEdgeInsetsZero);
                        BOOL isCandidateIcon = noCaps && (
                            (img.renderingMode != UIImageRenderingModeAlwaysTemplate &&
                             imSz.width >= 6.0 && imSz.height >= 6.0 && imSz.width <= 56.0 && imSz.height <= 56.0) ||
                            (img.renderingMode == UIImageRenderingModeAlwaysTemplate &&
                             imSz.width <= 48.0 && imSz.height <= 48.0)
                        );
                        CGSize vsz = selfObj.bounds.size;
                        BOOL isWideOrCap = (vsz.width > 60.0 || vsz.height > 60.0 || !noCaps);
                        if (isCandidateIcon && !isWideOrCap && !isInsideOwnView(selfObj)) {
                            BOOL prot = NO;
                            if (!isInSkippedContext(selfObj, &prot) && !isOverColoredOrPhotoSurface(selfObj)) {
                                if (isSmallMonochromeWhiteIcon(img)) {
                                    objc_setAssociatedObject(selfObj, &kOrigImageKey, img, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                                    img = [img imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
                                    convertedToDark = YES;
                                } else if (img.renderingMode == UIImageRenderingModeAlwaysTemplate &&
                                           mapLightTextToDarkForView(selfObj.tintColor, selfObj) != nil) {
                                    convertedToDark = YES;
                                }
                            }
                        }
                    }
                    if (orig) ((void (*)(id, SEL, UIImage *))orig)(selfObj, sel, img);
                    if (lightActive && !gThemeApplying && img && NSThread.isMainThread && selfObj.window) {
                        CGSize isz = selfObj.bounds.size;
                        if (isz.width >= 200.0 && isz.height >= 110.0) {
                            CGFloat winH = selfObj.window.bounds.size.height;
                            if (isz.height < winH * 0.52 && !isInsideOwnView(selfObj)) {
                                schedulePromoCardSubtreeResync(selfObj);
                            }
                        }
                    }
                    if (convertedToDark) {
                        BOOL prev = gThemeApplying;
                        gThemeApplying = YES;
                        if (!objc_getAssociatedObject(selfObj, &kOrigTintColorKey) && selfObj.tintColor) {
                            objc_setAssociatedObject(selfObj, &kOrigTintColorKey, selfObj.tintColor, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                        }
                        selfObj.tintColor = [UIColor colorWithWhite:0.08 alpha:1.0];
                        gThemeApplying = prev;
                    }
                });
                if (!class_addMethod(UIImageView.class, sel, imp, types)) orig = method_setImplementation(m, imp);
            }
        }

        // 6. UIButton.setImage:forState:
        {
            SEL sel = @selector(setImage:forState:);
            Method m = class_getInstanceMethod(UIButton.class, sel);
            if (m) {
                const char *types = method_getTypeEncoding(m);
                __block IMP orig = method_getImplementation(m);
                IMP imp = imp_implementationWithBlock(^(UIButton *selfObj, UIImage *img, UIControlState state) {
                    BOOL convertedToDark = NO;
                    if (EeveeIsLightThemeActive() && !gThemeApplying && img && NSThread.isMainThread && selfObj.window) {
                        CGSize imSz = img.size;
                        BOOL noCaps = UIEdgeInsetsEqualToEdgeInsets(img.capInsets, UIEdgeInsetsZero);
                        BOOL isCandidateIcon = noCaps && (
                            (img.renderingMode != UIImageRenderingModeAlwaysTemplate &&
                             imSz.width >= 6.0 && imSz.height >= 6.0 && imSz.width <= 56.0 && imSz.height <= 56.0) ||
                            (img.renderingMode == UIImageRenderingModeAlwaysTemplate &&
                             imSz.width <= 48.0 && imSz.height <= 48.0)
                        );
                        if (isCandidateIcon && !isInsideOwnView(selfObj)) {
                            BOOL prot = NO;
                            BOOL isWideTextPill = (selfObj.bounds.size.width > 60.0 && viewContainsLabel(selfObj));
                            if (!isWideTextPill && !isInSkippedContext(selfObj, &prot) && !isOverColoredOrPhotoSurface(selfObj)) {
                                if (isSmallMonochromeWhiteIcon(img)) {
                                    if (state == UIControlStateNormal) {
                                        objc_setAssociatedObject(selfObj, &kOrigImageKey, img, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                                    } else if (state == UIControlStateSelected) {
                                        objc_setAssociatedObject(selfObj, &kOrigBtnImgSelectedKey, img, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                                    } else if (state == UIControlStateHighlighted) {
                                        objc_setAssociatedObject(selfObj, &kOrigBtnImgHighlightedKey, img, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                                    }
                                    img = [img imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
                                    convertedToDark = YES;
                                } else if (img.renderingMode == UIImageRenderingModeAlwaysTemplate &&
                                           mapLightTextToDarkForView(selfObj.tintColor, selfObj) != nil) {
                                    convertedToDark = YES;
                                }
                            }
                        }
                    }
                    if (orig) ((void (*)(id, SEL, UIImage *, UIControlState))orig)(selfObj, sel, img, state);
                    if (convertedToDark) {
                        BOOL prev = gThemeApplying;
                        gThemeApplying = YES;
                        if (!objc_getAssociatedObject(selfObj, &kOrigTintColorKey) && selfObj.tintColor) {
                            objc_setAssociatedObject(selfObj, &kOrigTintColorKey, selfObj.tintColor, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                        }
                        selfObj.tintColor = [UIColor colorWithWhite:0.08 alpha:1.0];
                        if (selfObj.imageView) selfObj.imageView.tintColor = [UIColor colorWithWhite:0.08 alpha:1.0];
                        gThemeApplying = prev;
                    }
                });
                if (!class_addMethod(UIButton.class, sel, imp, types)) orig = method_setImplementation(m, imp);
            }
        }

        // 7. UIButton.setAttributedTitle:forState: & setConfiguration:
        {
            SEL sel = @selector(setAttributedTitle:forState:);
            Method m = class_getInstanceMethod(UIButton.class, sel);
            if (m) {
                const char *types = method_getTypeEncoding(m);
                __block IMP orig = method_getImplementation(m);
                IMP imp = imp_implementationWithBlock(^(UIButton *selfObj, NSAttributedString *attr, UIControlState state) {
                    if (EeveeIsLightThemeActive() && !gThemeApplying && NSThread.isMainThread) {
                        if (attr.length > 0 && selfObj.window && !isInsideOwnView(selfObj)) {
                            BOOL prot = NO;
                            if (!isInSkippedContext(selfObj, &prot) && !isOverColoredOrPhotoSurface(selfObj)) {
                                NSAttributedString *mapped = mapAttributedTextToLightForView(attr, selfObj);
                                if (mapped) {
                                    if (state == UIControlStateNormal) {
                                        objc_setAssociatedObject(selfObj, &kOrigBtnAttrTitleKey, [attr copy], OBJC_ASSOCIATION_COPY_NONATOMIC);
                                    }
                                    attr = mapped;
                                } else if (state == UIControlStateNormal) {
                                    clearAssociatedObjectIfPresent(selfObj, &kOrigBtnAttrTitleKey);
                                }
                            } else if (state == UIControlStateNormal) {
                                clearAssociatedObjectIfPresent(selfObj, &kOrigBtnAttrTitleKey);
                            }
                        } else if (state == UIControlStateNormal) {
                            clearAssociatedObjectIfPresent(selfObj, &kOrigBtnAttrTitleKey);
                        }
                    }
                    if (orig) ((void (*)(id, SEL, NSAttributedString *, UIControlState))orig)(selfObj, sel, attr, state);
                });
                if (!class_addMethod(UIButton.class, sel, imp, types)) orig = method_setImplementation(m, imp);
            }
        }
        if (@available(iOS 15.0, *)) {
            SEL sel = @selector(setConfiguration:);
            Method m = class_getInstanceMethod(UIButton.class, sel);
            if (m) {
                const char *types = method_getTypeEncoding(m);
                __block IMP orig = method_getImplementation(m);
                IMP imp = imp_implementationWithBlock(^(UIButton *selfObj, UIButtonConfiguration *cfg) {
                    BOOL shouldResyncChip = NO;
                    if (!gThemeApplying) {
                        if (EeveeIsLightThemeActive()) {
                            if (NSThread.isMainThread) {
                                clearAssociatedObjectIfPresent(selfObj, &kOrigBtnCfgFgKey);
                                clearAssociatedObjectIfPresent(selfObj, &kOrigBtnCfgBgKey);
                                clearAssociatedObjectIfPresent(selfObj, &kOrigBtnCfgBgViewKey);
                                clearAssociatedObjectIfPresent(selfObj, &kOrigBtnCfgImageKey);
                                clearAssociatedObjectIfPresent(selfObj, &kOrigBtnCfgAttrTitleKey);
                                if (cfg && selfObj.window && !isInsideOwnView(selfObj)) {
                                    BOOL prot = NO;
                                    if (!isInSkippedContext(selfObj, &prot)) {
                                        UIButtonConfiguration *copyCfg = nil;
                                        if (cfg.baseBackgroundColor && !isSpotifyGreen(cfg.baseBackgroundColor) &&
                                            !isTintedSurfaceColor(cfg.baseBackgroundColor)) {
                                            UIColor *mappedBg = mapDarkBgToLight(cfg.baseBackgroundColor, selfObj);
                                            if (mappedBg) {
                                                objc_setAssociatedObject(selfObj, &kOrigBtnCfgBgKey, cfg.baseBackgroundColor, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                                                copyCfg = [cfg copy];
                                                copyCfg.baseBackgroundColor = mappedBg;
                                            }
                                        }
                                        if (cfg.background.backgroundColor && !isSpotifyGreen(cfg.background.backgroundColor) &&
                                            !isTintedSurfaceColor(cfg.background.backgroundColor)) {
                                            UIColor *mappedBgV = mapDarkBgToLight(cfg.background.backgroundColor, selfObj);
                                            if (mappedBgV) {
                                                objc_setAssociatedObject(selfObj, &kOrigBtnCfgBgViewKey, cfg.background.backgroundColor, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                                                if (!copyCfg) copyCfg = [cfg copy];
                                                copyCfg.background.backgroundColor = mappedBgV;
                                            }
                                        }
                                        if (!isOverColoredOrPhotoSurface(selfObj)) {
                                            if (cfg.baseForegroundColor) {
                                                UIColor *mappedFg = mapLightTextToDarkForView(cfg.baseForegroundColor, selfObj);
                                                if (mappedFg) {
                                                    objc_setAssociatedObject(selfObj, &kOrigBtnCfgFgKey, cfg.baseForegroundColor, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                                                    if (!copyCfg) copyCfg = [cfg copy];
                                                    copyCfg.baseForegroundColor = mappedFg;
                                                }
                                            }
                                            if (cfg.attributedTitle.length > 0) {
                                                NSAttributedString *mappedAttr = mapAttributedTextToLightForView(cfg.attributedTitle, selfObj);
                                                if (mappedAttr) {
                                                    objc_setAssociatedObject(selfObj, &kOrigBtnCfgAttrTitleKey, [cfg.attributedTitle copy], OBJC_ASSOCIATION_COPY_NONATOMIC);
                                                    if (!copyCfg) copyCfg = [cfg copy];
                                                    copyCfg.attributedTitle = mappedAttr;
                                                }
                                            }
                                        }
                                        if (copyCfg) cfg = copyCfg;
                                        CGSize bsz = selfObj.bounds.size;
                                        if (bsz.width >= 24.0 && bsz.width <= 240.0 && bsz.height >= 24.0 && bsz.height <= 48.0) {
                                            shouldResyncChip = YES;
                                        }
                                    }
                                }
                            }
                        } else if (atomic_load_explicit(&gHasEverAppliedLightTheme, memory_order_relaxed) && NSThread.isMainThread) {
                            clearAssociatedObjectIfPresent(selfObj, &kOrigBtnCfgFgKey);
                            clearAssociatedObjectIfPresent(selfObj, &kOrigBtnCfgBgKey);
                            clearAssociatedObjectIfPresent(selfObj, &kOrigBtnCfgBgViewKey);
                            clearAssociatedObjectIfPresent(selfObj, &kOrigBtnCfgImageKey);
                            clearAssociatedObjectIfPresent(selfObj, &kOrigBtnCfgAttrTitleKey);
                        }
                    }
                    if (orig) ((void (*)(id, SEL, UIButtonConfiguration *))orig)(selfObj, sel, cfg);
                    if (shouldResyncChip) {
                        invalidateFrameSurfaceCache();
                        scheduleChipSubtreeResync(selfObj);
                    }
                });
                if (!class_addMethod(UIButton.class, sel, imp, types)) orig = method_setImplementation(m, imp);
            }
        }

        // 8. SPTEncoreIconView & Stock TabBar dynamic hooks (also lazily installed on first sight in case classes load late)
        installEncoreIconHooksIfNeeded();
        installStockTabBarInteractionHookIfNeeded();

        // 8A. UIView.setHidden: (pre-color BEFORE revealing hidden Lottie/static icon views inside visible stock TabBarView!)
        {
            SEL sel = @selector(setHidden:);
            Method m = class_getInstanceMethod(UIView.class, sel);
            if (m) {
                const char *types = method_getTypeEncoding(m);
                __block IMP orig = method_getImplementation(m);
                IMP imp = imp_implementationWithBlock(^(UIView *selfObj, BOOL hidden) {
                    if (!hidden && EeveeIsLightThemeActive() && !gThemeApplying && NSThread.isMainThread &&
                        !isInsideOwnView(selfObj) && isInsideVisibleStockTabBar(selfObj)) {
                        [CATransaction begin];
                        [CATransaction setDisableActions:YES];
                        EeveeApplyThemeToSubtree(selfObj);
                        [CATransaction commit];
                    }
                    if (orig) ((void (*)(id, SEL, BOOL))orig)(selfObj, sel, hidden);
                });
                if (!class_addMethod(UIView.class, sel, imp, types)) orig = method_setImplementation(m, imp);
            }
        }

        // 8B. UIVisualEffectView.setEffect: & layoutSubviews (keep playlist toolbar & search filter chips on light glass/blur!)
        {
            SEL sel = @selector(setEffect:);
            Method m = class_getInstanceMethod(UIVisualEffectView.class, sel);
            if (m) {
                const char *types = method_getTypeEncoding(m);
                __block IMP orig = method_getImplementation(m);
                IMP imp = imp_implementationWithBlock(^(UIVisualEffectView *selfObj, UIVisualEffect *effect) {
                    if (EeveeIsLightThemeActive() && !gThemeApplying && NSThread.isMainThread) {
                        if (!effect || chipHostHasAccentFill(selfObj)) {
                            if (hasToolbarChipOverride(selfObj)) {
                                BOOL prev = gThemeApplying;
                                gThemeApplying = YES;
                                clearToolbarChipDecorationKeepingEffect(selfObj);
                                gThemeApplying = prev;
                            }
                        } else if (!isGlassVisualEffect(effect) && isToolbarChipVisualEffectView(selfObj)) {
                            BOOL prot = NO;
                            if (!isInSkippedContext(selfObj, &prot)) {
                                objc_setAssociatedObject(selfObj, &kOrigVisualEffectKey, effect, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                                BOOL prev = gThemeApplying;
                                gThemeApplying = YES;
                                BOOL isGlass = NO;
                                UIVisualEffect *replacement = createLightToolbarChipEffect(&isGlass);
                                if (orig) ((void (*)(id, SEL, UIVisualEffect *))orig)(selfObj, sel, replacement);
                                applyLightToolbarChipEffectOnView(selfObj, effect);
                                gThemeApplying = prev;
                                return;
                            }
                        }
                    }
                    if (orig) ((void (*)(id, SEL, UIVisualEffect *))orig)(selfObj, sel, effect);
                });
                if (!class_addMethod(UIVisualEffectView.class, sel, imp, types)) orig = method_setImplementation(m, imp);
            }
        }
        swizzleVoidNoArg(UIVisualEffectView.class, @selector(layoutSubviews), ^(id selfObj) {
            if (!EeveeIsLightThemeActive() || gThemeApplying || !NSThread.isMainThread) return;
            UIVisualEffectView *ve = (UIVisualEffectView *)selfObj;
            if (!ve.window) return;
            if (hasToolbarChipOverride(ve) && chipHostHasAccentFill(ve)) {
                BOOL prev = gThemeApplying;
                gThemeApplying = YES;
                restoreToolbarChipEffectOnView(ve);
                clearToolbarChipDecorationKeepingEffect(ve);
                gThemeApplying = prev;
                return;
            }
            if (!ve.effect || isGlassVisualEffect(ve.effect) || ![ve.effect isKindOfClass:UIBlurEffect.class]) return;
            if (!isToolbarChipVisualEffectView(ve)) return;
            BOOL prot = NO;
            if (isInSkippedContext(ve, &prot)) return;
            BOOL prev = gThemeApplying;
            gThemeApplying = YES;
            applyLightToolbarChipEffectOnView(ve, nil);
            gThemeApplying = prev;
        });

        // 8C. Bidirectional keyboard appearance (Light in Light mode, Dark in Dark mode even if OS is Light)
        // and UITextField / UITextView dynamic text color hooks (prevents search bar text turning white on submit).
        installKeyboardAppearanceHooksOnClass(UITextField.class, YES);
        installKeyboardAppearanceHooksOnClass(UITextView.class, YES);
        installKeyboardAppearanceHooksOnClass(UISearchBar.class, YES);
        installKeyboardAppearanceHooksOnClass(NSClassFromString(@"UITextInputTraits"), NO);
        installTextInputColorHooks();

        // 8B. UIView.setOverrideUserInterfaceStyle: (prevent Spotify sheets/UIDropShadowView from locking Dark Liquid Glass!)
        if (@available(iOS 13.0, *)) {
            SEL sel = @selector(setOverrideUserInterfaceStyle:);
            Method m = class_getInstanceMethod(UIView.class, sel);
            if (m) {
                const char *types = method_getTypeEncoding(m);
                __block IMP orig = method_getImplementation(m);
                IMP imp = imp_implementationWithBlock(^(UIView *selfObj, UIUserInterfaceStyle style) {
                    if (!gThemeApplying) {
                        if (EeveeIsLightThemeActive()) {
                            if (style == UIUserInterfaceStyleDark && NSThread.isMainThread && !isInsideOwnView(selfObj) &&
                                isSheetOrModalContainerView(selfObj) && !subtreeContainsProtectedDarkView(selfObj)) {
                                objc_setAssociatedObject(selfObj, &kOrigOverrideStyleKey, @(style), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                                style = UIUserInterfaceStyleLight;
                            } else if (style != UIUserInterfaceStyleDark && NSThread.isMainThread) {
                                clearAssociatedObjectIfPresent(selfObj, &kOrigOverrideStyleKey);
                            }
                        } else if (style != UIUserInterfaceStyleDark &&
                                   atomic_load_explicit(&gHasEverAppliedLightTheme, memory_order_relaxed) &&
                                   NSThread.isMainThread) {
                            clearAssociatedObjectIfPresent(selfObj, &kOrigOverrideStyleKey);
                        }
                    }
                    if (orig) ((void (*)(id, SEL, UIUserInterfaceStyle))orig)(selfObj, sel, style);
                });
                if (!class_addMethod(UIView.class, sel, imp, types)) orig = method_setImplementation(m, imp);
            }
        }

        // 9. UIView.setBackgroundColor:
        {
            SEL sel = @selector(setBackgroundColor:);
            Method m = class_getInstanceMethod(UIView.class, sel);
            if (m) {
                const char *types = method_getTypeEncoding(m);
                __block IMP orig = method_getImplementation(m);
                IMP imp = imp_implementationWithBlock(^(UIView *selfObj, UIColor *color) {
                    BOOL shouldSyncStockMiniPlayer = NO;
                    BOOL shouldSyncPromoCard = NO;
                    BOOL shouldSyncChip = NO;
                    BOOL shouldInvalidateSurface = NO;
                    if (EeveeIsLightThemeActive() && !gThemeApplying && NSThread.isMainThread) {
                        if (!color) {
                            clearAssociatedObjectIfPresent(selfObj, &kOrigBgColorKey);
                        } else if (!isLayerInterceptedBG(selfObj.layer)) {
                            CGFloat r = 0, g = 0, b = 0, a = 0;
                            if (!isColorVisible(color, &r, &g, &b, &a)) {
                                clearAssociatedObjectIfPresent(selfObj, &kOrigBgColorKey);
                            } else {
                                CGFloat maxC = MAX(r, MAX(g, b));
                                CGFloat minC = MIN(r, MIN(g, b));
                                CGFloat chroma = maxC - minC;
                                CGSize bsz = selfObj.bounds.size;
                                BOOL isChipSize = (bsz.width >= 24.0 && bsz.width <= 240.0 && bsz.height >= 24.0 && bsz.height <= 48.0);
                                if (chroma > 0.09 && (!selfObj.window || bsz.width < 20.0 || bsz.height < 20.0)) {
                                    clearAssociatedObjectIfPresent(selfObj, &kOrigBgColorKey);
                                } else if (!isInsideOwnView(selfObj)) {
                                    BOOL prot = NO;
                                    if (!isInSkippedContext(selfObj, &prot)) {
                                        if (selfObj.window && a >= 0.30) {
                                            CGFloat luma = 0.299 * r + 0.587 * g + 0.114 * b;
                                            if (chroma > 0.09 || luma <= 0.35 || isChipSize) {
                                                shouldInvalidateSurface = YES;
                                            }
                                        }
                                        BOOL hadMappedOrig = (objc_getAssociatedObject(selfObj, &kOrigBgColorKey) != nil);
                                        BOOL wasAccent = (selfObj.backgroundColor && (isSpotifyGreen(selfObj.backgroundColor) || isTintedSurfaceColor(selfObj.backgroundColor)));
                                        if (!isSpotifyGreen(color)) {
                                            UIColor *mapped = mapDarkBgToLight(color, selfObj);
                                            if (mapped) {
                                                objc_setAssociatedObject(selfObj, &kOrigBgColorKey, color, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                                                color = mapped;
                                                if (selfObj.window && isChipSize && wasAccent) {
                                                    shouldSyncChip = YES;
                                                }
                                            } else {
                                                clearAssociatedObjectIfPresent(selfObj, &kOrigBgColorKey);
                                                if (selfObj.window && isChipSize && (hadMappedOrig || isTintedSurfaceColor(color))) {
                                                    shouldSyncChip = YES;
                                                }
                                                if (selfObj.window &&
                                                    (isTintedSurfaceColor(color) || isPreservedDarkSurfaceColor(color, selfObj, bsz))) {
                                                    CGFloat winH = selfObj.window.bounds.size.height;
                                                    if (bsz.width >= 68.0 && bsz.height >= 26.0 && bsz.height < winH * 0.52) {
                                                        shouldSyncPromoCard = YES;
                                                    }
                                                }
                                            }
                                        } else {
                                            clearAssociatedObjectIfPresent(selfObj, &kOrigBgColorKey);
                                            if (selfObj.window && isChipSize) {
                                                shouldSyncChip = YES;
                                            }
                                        }
                                        if (selfObj.window &&
                                            bsz.width >= 150.0 && bsz.height >= 36.0 && bsz.height <= 120.0 &&
                                            isInsideNowPlayingBar(selfObj) && !isInsideGlassNowPlayingBar(selfObj)) {
                                            shouldSyncStockMiniPlayer = YES;
                                        }
                                    }
                                }
                            }
                        }
                    }
                    if (orig) ((void (*)(id, SEL, UIColor *))orig)(selfObj, sel, color);
                    if (shouldInvalidateSurface) {
                        invalidateFrameSurfaceCache();
                    }
                    if (shouldSyncStockMiniPlayer) {
                        __weak UIView *weakCard = selfObj;
                        dispatch_async(dispatch_get_main_queue(), ^{
                            UIView *card = weakCard;
                            if (card && card.window && EeveeIsLightThemeActive() && !isInsideGlassNowPlayingBar(card)) {
                                EeveeApplyThemeToSubtree(card);
                            }
                        });
                    } else if (shouldSyncChip) {
                        scheduleChipSubtreeResync(selfObj);
                    } else if (shouldSyncPromoCard) {
                        schedulePromoCardSubtreeResync(selfObj);
                    }
                });
                if (!class_addMethod(UIView.class, sel, imp, types)) orig = method_setImplementation(m, imp);
            }
        }

        // 10. CALayer.setBackgroundColor: (strictly main-thread guarded; also catches non-view decorative sublayers)
        {
            SEL sel = @selector(setBackgroundColor:);
            Method m = class_getInstanceMethod(CALayer.class, sel);
            if (m) {
                const char *types = method_getTypeEncoding(m);
                __block IMP orig = method_getImplementation(m);
                IMP imp = imp_implementationWithBlock(^(CALayer *selfObj, CGColorRef cgColor) {
                    UIColor *mappedHold = nil;
                    UIView *promoSyncOwner = nil;
                    UIView *chipSyncOwner = nil;
                    BOOL shouldInvalidateSurface = NO;
                    if (EeveeIsLightThemeActive() && !gThemeApplying && NSThread.isMainThread && !isLayerInterceptedBG(selfObj)) {
                        if (!cgColor) {
                            clearAssociatedObjectIfPresent(selfObj, &kOrigLayerBgKey);
                        } else {
                            CGFloat r = 0, g = 0, b = 0, a = 0;
                            if (!isCGColorVisible(cgColor, &r, &g, &b, &a)) {
                                clearAssociatedObjectIfPresent(selfObj, &kOrigLayerBgKey);
                            } else {
                                CGFloat maxC = MAX(r, MAX(g, b));
                                CGFloat minC = MIN(r, MIN(g, b));
                                CGFloat chroma = maxC - minC;
                                CGSize lsz = selfObj.bounds.size;
                                BOOL isChipSize = (lsz.width >= 24.0 && lsz.width <= 240.0 && lsz.height >= 24.0 && lsz.height <= 48.0);
                                if (chroma > 0.09 && (lsz.width < 20.0 || lsz.height < 20.0)) {
                                    clearAssociatedObjectIfPresent(selfObj, &kOrigLayerBgKey);
                                } else {
                                    UIView *owner = ownerViewForLayer(selfObj);
                                    if (owner && !isInsideOwnView(owner)) {
                                        BOOL wasAccent = (selfObj.backgroundColor &&
                                                          (isCGColorSpotifyGreen(selfObj.backgroundColor) || isCGColorTintedSurface(selfObj.backgroundColor)));
                                        if (isCGColorSpotifyGreen(cgColor)) {
                                            clearAssociatedObjectIfPresent(selfObj, &kOrigLayerBgKey);
                                            if (owner.window) {
                                                shouldInvalidateSurface = YES;
                                                if (isChipSize) chipSyncOwner = owner;
                                            }
                                        } else {
                                            BOOL prot = NO;
                                            if (!isInSkippedContext(owner, &prot)) {
                                                if (owner.window && a >= 0.30) {
                                                    CGFloat luma = 0.299 * r + 0.587 * g + 0.114 * b;
                                                    if (chroma > 0.09 || luma <= 0.35 || isChipSize) {
                                                        shouldInvalidateSurface = YES;
                                                    }
                                                }
                                                UIColor *origU = [UIColor colorWithCGColor:cgColor];
                                                mappedHold = mapDarkBgToLightSized(origU, owner, lsz);
                                                if (mappedHold) {
                                                    objc_setAssociatedObject(selfObj, &kOrigLayerBgKey, origU, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                                                    cgColor = mappedHold.CGColor;
                                                    if (owner.window && isChipSize && wasAccent) {
                                                        chipSyncOwner = owner;
                                                    }
                                                } else {
                                                    clearAssociatedObjectIfPresent(selfObj, &kOrigLayerBgKey);
                                                    if (owner.window &&
                                                        (isTintedSurfaceColor(origU) || isPreservedDarkSurfaceColor(origU, owner, lsz))) {
                                                        CGFloat winH = owner.window.bounds.size.height;
                                                        if (lsz.width >= 68.0 && lsz.height >= 26.0 && lsz.height < winH * 0.52) {
                                                            promoSyncOwner = owner;
                                                        } else if (isChipSize) {
                                                            chipSyncOwner = owner;
                                                        }
                                                    }
                                                }
                                            } else {
                                                clearAssociatedObjectIfPresent(selfObj, &kOrigLayerBgKey);
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                    if (orig) ((void (*)(id, SEL, CGColorRef))orig)(selfObj, sel, cgColor);
                    if (shouldInvalidateSurface) {
                        invalidateFrameSurfaceCache();
                    }
                    if (chipSyncOwner) {
                        scheduleChipSubtreeResync(chipSyncOwner);
                    } else if (promoSyncOwner) {
                        schedulePromoCardSubtreeResync(promoSyncOwner);
                    }
                });
                if (!class_addMethod(CALayer.class, sel, imp, types)) orig = method_setImplementation(m, imp);
            }
        }

        // 10A. CALayer.display & CALayer.setContents: for SPTEncoreIconView
        // Spotify's Swift modules (e.g. NavigationUI_TabBarImpl / Element_UIKit) mutate SPTEncoreIconView colors via
        // Swift direct dispatch (bypassing ObjC setForegroundColor:) and commit rasterized CGImages into layer.contents.
        // Intercepting display (before draw) and setContents: (in-place CGImage tinting before pixels hit the screen)
        // eliminates frame-0 cold-launch white flashes and all-tab tap flickers with zero timers!
        {
            SEL sel = @selector(display);
            Method m = class_getInstanceMethod(CALayer.class, sel);
            if (m) {
                const char *types = method_getTypeEncoding(m);
                __block IMP orig = method_getImplementation(m);
                IMP imp = imp_implementationWithBlock(^(CALayer *selfObj) {
                    if (gEncoreIconCls && EeveeIsLightThemeActive() && !gThemeApplying && NSThread.isMainThread) {
                        id del = selfObj.delegate;
                        if (del && [del isKindOfClass:gEncoreIconCls]) {
                            UIView *v = (UIView *)del;
                            BOOL prot = NO;
                            if ((v.window || isInsideVisibleStockTabBar(v)) &&
                                !isInsideOwnView(v) && !isObjectPinned(v) &&
                                !isInSkippedContext(v, &prot) && !isOverColoredOrPhotoSurface(v)) {
                                BOOL prev = gThemeApplying;
                                gThemeApplying = YES;
                                applyLightThemeToEncoreIcon(v);
                                gThemeApplying = prev;
                            }
                        }
                    }
                    if (orig) ((void (*)(id, SEL))orig)(selfObj, sel);
                });
                if (!class_addMethod(CALayer.class, sel, imp, types)) orig = method_setImplementation(m, imp);
            }
        }
        {
            SEL sel = @selector(setContents:);
            Method m = class_getInstanceMethod(CALayer.class, sel);
            if (m) {
                const char *types = method_getTypeEncoding(m);
                __block IMP orig = method_getImplementation(m);
                IMP imp = imp_implementationWithBlock(^(CALayer *selfObj, id contents) {
                    CGImageRef tintedToRelease = NULL;
                    BOOL disableAnim = NO;
                    if (gEncoreIconCls && EeveeIsLightThemeActive() && !gThemeApplying && NSThread.isMainThread) {
                        id del = selfObj.delegate;
                        if (del && [del isKindOfClass:gEncoreIconCls]) {
                            UIView *v = (UIView *)del;
                            if (contents && CFGetTypeID((__bridge CFTypeRef)contents) == CGImageGetTypeID()) {
                                BOOL prot = NO;
                                if ((v.window || isInsideVisibleStockTabBar(v)) &&
                                    !isInsideOwnView(v) && !isObjectPinned(v) &&
                                    !isInSkippedContext(v, &prot) && !isOverColoredOrPhotoSurface(v)) {
                                    UIColor *targetTint = encoreIconEffectiveMappedDarkColor(v);
                                    if (!targetTint && isInsideVisibleStockTabBar(v) &&
                                        isMonochromeLightCGImage((__bridge CGImageRef)contents)) {
                                        UIColor *eff = encoreIconCurrentEffectiveColor(v);
                                        if (eff && !isSpotifyGreen(eff) && !isHighSaturationColor(eff)) {
                                            targetTint = eff;
                                        }
                                    }
                                    if (targetTint) {
                                        objc_setAssociatedObject(selfObj, &kOrigLayerContentsKey, contents, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                                        tintedToRelease = createTintedCGImage((__bridge CGImageRef)contents, targetTint);
                                        if (tintedToRelease) {
                                            contents = (__bridge id)tintedToRelease;
                                            disableAnim = YES;
                                        }
                                    } else {
                                        clearAssociatedObjectIfPresent(selfObj, &kOrigLayerContentsKey);
                                    }
                                }
                            } else if (!contents) {
                                clearAssociatedObjectIfPresent(selfObj, &kOrigLayerContentsKey);
                            }
                        }
                    }
                    if (disableAnim) {
                        [CATransaction begin];
                        [CATransaction setDisableActions:YES];
                    }
                    if (orig) ((void (*)(id, SEL, id))orig)(selfObj, sel, contents);
                    if (disableAnim) {
                        [CATransaction commit];
                    }
                    if (tintedToRelease) {
                        CGImageRelease(tintedToRelease);
                    }
                    // When a custom drawRect:/SwiftUI card background layer receives a new rendered backing store,
                    // invalidate its sampled cache and schedule a lightweight subtree resync only if dark/tinted changed.
                    if (contents && EeveeIsLightThemeActive() && !gThemeApplying && NSThread.isMainThread) {
                        CGSize lsz = selfObj.bounds.size;
                        if (lsz.width >= 180.0 && lsz.height >= 96.0) {
                            id del = selfObj.delegate;
                            if ([del isKindOfClass:UIView.class] && (!gEncoreIconCls || ![del isKindOfClass:gEncoreIconCls])) {
                                UIView *owner = (UIView *)del;
                                if (owner.window && lsz.height < owner.window.bounds.size.height * 0.52 &&
                                    !isExcludedFromCardBackingSample(owner)) {
                                    NSDictionary *oldSample = objc_getAssociatedObject(owner, &kSampledCardBgCacheKey);
                                    BOOL prevDarkOrTinted = oldSample ? [oldSample[@"r"] boolValue] : NO;
                                    if (oldSample) {
                                        objc_setAssociatedObject(owner, &kSampledCardBgCacheKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                                    }
                                    NSNumber *lastPtr = objc_getAssociatedObject(owner, &kLastSyncedCardContentsKey);
                                    unsigned long long curPtr = (unsigned long long)(uintptr_t)(__bridge void *)contents;
                                    if (!lastPtr || lastPtr.unsignedLongLongValue != curPtr) {
                                        objc_setAssociatedObject(owner, &kLastSyncedCardContentsKey, @(curPtr), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                                        invalidateFrameSurfaceCache();
                                        BOOL nowDarkOrTinted = sampleRenderedLayerContentsIsDarkOrTinted(owner, NO);
                                        if (nowDarkOrTinted || prevDarkOrTinted) {
                                            schedulePromoCardSubtreeResync(owner);
                                        }
                                    }
                                }
                            }
                        }
                    }
                });
                if (!class_addMethod(CALayer.class, sel, imp, types)) orig = method_setImplementation(m, imp);
            }
        }

        // 10B. CAShapeLayer.setFillColor: & setStrokeColor: (Encore Box/Button card backgrounds + small vector icons)
        {
            SEL sel = @selector(setFillColor:);
            Method m = class_getInstanceMethod(CAShapeLayer.class, sel);
            if (m) {
                const char *types = method_getTypeEncoding(m);
                __block IMP orig = method_getImplementation(m);
                IMP imp = imp_implementationWithBlock(^(CAShapeLayer *selfObj, CGColorRef cgColor) {
                    UIColor *mappedHold = nil;
                    UIView *promoSyncOwner = nil;
                    UIView *chipSyncOwner = nil;
                    BOOL shouldInvalidateSurface = NO;
                    if (EeveeIsLightThemeActive() && !gThemeApplying && NSThread.isMainThread) {
                        if (!cgColor) {
                            clearAssociatedObjectIfPresent(selfObj, &kOrigShapeFillKey);
                        } else {
                            CGFloat r = 0, g = 0, b = 0, a = 0;
                            if (!isCGColorVisible(cgColor, &r, &g, &b, &a)) {
                                clearAssociatedObjectIfPresent(selfObj, &kOrigShapeFillKey);
                            } else {
                                UIView *owner = ownerViewForLayer(selfObj);
                                if (owner && !isInsideOwnView(owner) && (!selfObj.hidden || isInsideVisibleStockTabBar(owner))) {
                                    BOOL prot = NO;
                                    if (!isInSkippedContext(owner, &prot)) {
                                        CGSize sz = shapeLayerEffectiveSize(selfObj, owner);
                                        BOOL isChipSize = (sz.width >= 24.0 && sz.width <= 240.0 && sz.height >= 24.0 && sz.height <= 48.0);
                                        if (owner.window && a >= 0.30 && sz.width >= 20.0 && sz.height >= 20.0) {
                                            CGFloat chroma = MAX(r, MAX(g, b)) - MIN(r, MIN(g, b));
                                            CGFloat luma = 0.299 * r + 0.587 * g + 0.114 * b;
                                            if (chroma > 0.09 || luma <= 0.35 || isChipSize) {
                                                shouldInvalidateSurface = YES;
                                            }
                                        }
                                        BOOL wasAccent = (selfObj.fillColor &&
                                                          (isCGColorSpotifyGreen(selfObj.fillColor) || isCGColorTintedSurface(selfObj.fillColor)));
                                        UIColor *origU = [UIColor colorWithCGColor:cgColor];
                                        BOOL isBgShape = isEncoreBackgroundShapeLayer(selfObj);
                                        BOOL isPillButtonHost = isPillButtonHostView(owner);
                                        BOOL isSmallIcon = isSmallIconShapeLayer(selfObj, owner, sz);
                                        if (isSmallIcon) {
                                            if (!isOverColoredOrPhotoSurface(owner)) {
                                                mappedHold = mapLightTextToDarkForView(origU, owner);
                                            }
                                        } else if ((isBgShape || isPillButtonHost || sz.width > 56.0 || sz.height > 56.0) &&
                                                   !isInsideBrowseCategoryCard(owner) &&
                                                   !isInsideDarkOrColoredPromoCard(owner) &&
                                                   !isSpotifyGreen(origU) && !isTintedSurfaceColor(origU)) {
                                            mappedHold = mapDarkBgToLightSized(origU, owner, sz);
                                            if (!mappedHold && isPillButtonHost && !isOverColoredOrPhotoSurface(owner)) {
                                                if (a >= 0.85 && MIN(r, MIN(g, b)) >= 0.90) {
                                                    mappedHold = [UIColor colorWithRed:0.906 green:0.906 blue:0.929 alpha:a];
                                                }
                                            }
                                        }
                                        if (mappedHold) {
                                            objc_setAssociatedObject(selfObj, &kOrigShapeFillKey, origU, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                                            cgColor = mappedHold.CGColor;
                                            if (!isSmallIcon && owner.window && isChipSize && wasAccent) {
                                                chipSyncOwner = owner;
                                            }
                                        } else {
                                            clearAssociatedObjectIfPresent(selfObj, &kOrigShapeFillKey);
                                            if (!isSmallIcon && owner.window) {
                                                if (isChipSize && (isSpotifyGreen(origU) || isTintedSurfaceColor(origU))) {
                                                    chipSyncOwner = owner;
                                                } else if ((isTintedSurfaceColor(origU) || isPreservedDarkSurfaceColor(origU, owner, sz)) &&
                                                           sz.width >= 68.0 && sz.height >= 26.0 && sz.height < owner.window.bounds.size.height * 0.52) {
                                                    promoSyncOwner = owner;
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                    if (orig) ((void (*)(id, SEL, CGColorRef))orig)(selfObj, sel, cgColor);
                    if (shouldInvalidateSurface) {
                        invalidateFrameSurfaceCache();
                    }
                    if (chipSyncOwner) {
                        scheduleChipSubtreeResync(chipSyncOwner);
                    } else if (promoSyncOwner) {
                        schedulePromoCardSubtreeResync(promoSyncOwner);
                    }
                });
                if (!class_addMethod(CAShapeLayer.class, sel, imp, types)) orig = method_setImplementation(m, imp);
            }
        }
        {
            SEL sel = @selector(setStrokeColor:);
            Method m = class_getInstanceMethod(CAShapeLayer.class, sel);
            if (m) {
                const char *types = method_getTypeEncoding(m);
                __block IMP orig = method_getImplementation(m);
                IMP imp = imp_implementationWithBlock(^(CAShapeLayer *selfObj, CGColorRef cgColor) {
                    UIColor *mappedHold = nil;
                    if (EeveeIsLightThemeActive() && !gThemeApplying && NSThread.isMainThread) {
                        if (!cgColor) {
                            clearAssociatedObjectIfPresent(selfObj, &kOrigShapeStrokeKey);
                        } else {
                            CGFloat r = 0, g = 0, b = 0, a = 0;
                            BOOL maybeMappable = isCGColorVisible(cgColor, &r, &g, &b, &a) && a >= 0.15 &&
                                                 (MAX(r, MAX(g, b)) - MIN(r, MIN(g, b))) <= 0.12 &&
                                                 (0.299 * r + 0.587 * g + 0.114 * b) >= 0.34;
                            if (!maybeMappable) {
                                clearAssociatedObjectIfPresent(selfObj, &kOrigShapeStrokeKey);
                            } else {
                                UIView *owner = ownerViewForLayer(selfObj);
                                if (owner && !isInsideOwnView(owner) &&
                                    ((owner.window && !selfObj.hidden) || isInsideVisibleStockTabBar(owner))) {
                                    BOOL prot = NO;
                                    if (!isInSkippedContext(owner, &prot) && !isOverColoredOrPhotoSurface(owner)) {
                                        UIColor *origU = [UIColor colorWithCGColor:cgColor];
                                        CGSize sz = shapeLayerEffectiveSize(selfObj, owner);
                                        BOOL isSmallIcon = isSmallIconShapeLayer(selfObj, owner, sz);
                                        mappedHold = isSmallIcon ? mapLightTextToDarkForView(origU, owner) : mapLightBorderToDark(origU);
                                        if (mappedHold) {
                                            objc_setAssociatedObject(selfObj, &kOrigShapeStrokeKey, origU, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                                            cgColor = mappedHold.CGColor;
                                        } else {
                                            clearAssociatedObjectIfPresent(selfObj, &kOrigShapeStrokeKey);
                                        }
                                    }
                                }
                            }
                        }
                    }
                    if (orig) ((void (*)(id, SEL, CGColorRef))orig)(selfObj, sel, cgColor);
                });
                if (!class_addMethod(CAShapeLayer.class, sel, imp, types)) orig = method_setImplementation(m, imp);
            }
        }

        // 10C. CAShapeLayer.addAnimation:forKey: (catch Lottie white icon animations re-triggered on active tab re-tap / buttons!)
        {
            SEL sel = @selector(addAnimation:forKey:);
            Method m = class_getInstanceMethod(CAShapeLayer.class, sel);
            if (m) {
                const char *types = method_getTypeEncoding(m);
                __block IMP orig = method_getImplementation(m);
                IMP imp = imp_implementationWithBlock(^(CAShapeLayer *selfObj, CAAnimation *anim, NSString *key) {
                    if (EeveeIsLightThemeActive() && !gThemeApplying && NSThread.isMainThread && anim) {
                        BOOL isColorAnim = [anim isKindOfClass:CAAnimationGroup.class] ||
                                           [anim isKindOfClass:CAKeyframeAnimation.class] ||
                                           [anim isKindOfClass:CABasicAnimation.class];
                        if (isColorAnim) {
                            UIView *owner = ownerViewForLayer(selfObj);
                            if (owner && !isInsideOwnView(owner)) {
                                BOOL prot = NO;
                                if (!isInSkippedContext(owner, &prot) && !isOverColoredOrPhotoSurface(owner)) {
                                    CGSize sz = shapeLayerEffectiveSize(selfObj, owner);
                                    if (isSmallIconShapeLayer(selfObj, owner, sz)) {
                                        CAAnimation *mappedAnim = mappedLightIconAnimation(anim, owner);
                                        if (mappedAnim) {
                                            if (key) {
                                                NSMutableDictionary<NSString *, CAAnimation *> *origMap = objc_getAssociatedObject(selfObj, &kOrigShapeAnimsKey);
                                                if (!origMap) {
                                                    origMap = [NSMutableDictionary dictionary];
                                                    objc_setAssociatedObject(selfObj, &kOrigShapeAnimsKey, origMap, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                                                }
                                                origMap[key] = [anim copy];
                                            }
                                            anim = mappedAnim;
                                        }
                                    }
                                }
                            }
                        }
                    }
                    if (orig) ((void (*)(id, SEL, CAAnimation *, NSString *))orig)(selfObj, sel, anim, key);
                });
                if (!class_addMethod(CAShapeLayer.class, sel, imp, types)) orig = method_setImplementation(m, imp);
            }
        }

        // 11. CAGradientLayer.setColors: (main-thread guarded)
        {
            SEL sel = @selector(setColors:);
            Method m = class_getInstanceMethod(CAGradientLayer.class, sel);
            if (m) {
                const char *types = method_getTypeEncoding(m);
                __block IMP orig = method_getImplementation(m);
                IMP imp = imp_implementationWithBlock(^(CAGradientLayer *selfObj, NSArray *colors) {
                    UIView *promoSyncOwner = nil;
                    UIView *headerResyncHost = nil;
                    BOOL shouldInvalidateSurface = NO;
                    if (EeveeIsLightThemeActive() && !gThemeApplying && colors.count > 0 && NSThread.isMainThread) {
                        UIView *owner = ownerViewForLayer(selfObj);
                        if (owner && !isInsideOwnView(owner)) {
                            if (owner.window) shouldInvalidateSurface = YES;
                            BOOL prot = NO;
                            if (!isInSkippedContext(owner, &prot) && !isGradientProtectedContext(owner)) {
                                BOOL isGradView = (getClassFlags(owner.class) & EeveeClsFlagGradientViewOnly) != 0;
                                if (owner.window || isGradView) {
                                    NSArray *mapped = mappedLightGradientColors(colors, selfObj, owner);
                                    if (mapped) {
                                        objc_setAssociatedObject(selfObj, &kOrigGradColorsKey, [colors copy], OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                                        colors = mapped;
                                        if (owner.window && owner.superview) {
                                            CGFloat w = MAX(selfObj.bounds.size.width, owner.bounds.size.width);
                                            if (w >= owner.window.bounds.size.width * 0.65) {
                                                headerResyncHost = owner.superview;
                                            }
                                        }
                                    } else {
                                        clearAssociatedObjectIfPresent(selfObj, &kOrigGradColorsKey);
                                        if (owner.window) {
                                            promoSyncOwner = owner;
                                        }
                                    }
                                }
                            } else if (owner.window && !prot) {
                                promoSyncOwner = owner;
                            }
                        }
                    }
                    if (orig) ((void (*)(id, SEL, NSArray *))orig)(selfObj, sel, colors);
                    if (shouldInvalidateSurface) {
                        invalidateFrameSurfaceCache();
                    }
                    if (headerResyncHost && objc_getAssociatedObject(headerResyncHost, &kPendingHeaderResyncKey) == nil) {
                        objc_setAssociatedObject(headerResyncHost, &kPendingHeaderResyncKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                        __weak UIView *weakHost = headerResyncHost;
                        dispatch_async(dispatch_get_main_queue(), ^{
                            UIView *host = weakHost;
                            if (!host) return;
                            objc_setAssociatedObject(host, &kPendingHeaderResyncKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                            if (!host.window || !EeveeIsLightThemeActive() || isInsideOwnView(host)) return;
                            [CATransaction begin];
                            [CATransaction setDisableActions:YES];
                            EeveeApplyThemeToSubtree(host);
                            [CATransaction commit];
                        });
                    } else if (promoSyncOwner && gradientLayerHasDarkOrTintedSurface(selfObj)) {
                        CGSize gsz = selfObj.bounds.size;
                        if (gsz.width <= 1.0 || gsz.height <= 1.0) gsz = promoSyncOwner.bounds.size;
                        CGFloat winH = promoSyncOwner.window.bounds.size.height;
                        if (gsz.width >= 140.0 && gsz.height >= 80.0 && gsz.height < winH * 0.52) {
                            schedulePromoCardSubtreeResync(promoSyncOwner);
                        }
                    }
                });
                if (!class_addMethod(CAGradientLayer.class, sel, imp, types)) orig = method_setImplementation(m, imp);
            }
        }

        // 12. CALayer.setBorderColor: & setShadowOpacity: (main-thread guarded)
        {
            SEL sel = @selector(setBorderColor:);
            Method m = class_getInstanceMethod(CALayer.class, sel);
            if (m) {
                const char *types = method_getTypeEncoding(m);
                __block IMP orig = method_getImplementation(m);
                IMP imp = imp_implementationWithBlock(^(CALayer *selfObj, CGColorRef cgColor) {
                    UIColor *mappedHold = nil;
                    if (!gThemeApplying) {
                        if (EeveeIsLightThemeActive()) {
                            if (NSThread.isMainThread) {
                                if (!cgColor) {
                                    clearAssociatedObjectIfPresent(selfObj, &kOrigBorderColorKey);
                                } else {
                                    CGFloat r = 0, g = 0, b = 0, a = 0;
                                    BOOL maybeLightBorder = isCGColorVisible(cgColor, &r, &g, &b, &a) && a >= 0.15 &&
                                                            (MAX(r, MAX(g, b)) - MIN(r, MIN(g, b))) <= 0.12 &&
                                                            (0.299 * r + 0.587 * g + 0.114 * b) >= 0.45;
                                    if (!maybeLightBorder) {
                                        clearAssociatedObjectIfPresent(selfObj, &kOrigBorderColorKey);
                                    } else {
                                        UIView *owner = ownerViewForLayer(selfObj);
                                        if (owner && owner.window && !isInsideOwnView(owner)) {
                                            BOOL prot = NO;
                                            if (!isInSkippedContext(owner, &prot) && !isOverColoredOrPhotoSurface(owner)) {
                                                UIColor *origU = [UIColor colorWithCGColor:cgColor];
                                                mappedHold = mapLightBorderToDark(origU);
                                                if (mappedHold) {
                                                    objc_setAssociatedObject(selfObj, &kOrigBorderColorKey, origU, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                                                    cgColor = mappedHold.CGColor;
                                                } else {
                                                    clearAssociatedObjectIfPresent(selfObj, &kOrigBorderColorKey);
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                        } else if (!cgColor && atomic_load_explicit(&gHasEverAppliedLightTheme, memory_order_relaxed) && NSThread.isMainThread) {
                            clearAssociatedObjectIfPresent(selfObj, &kOrigBorderColorKey);
                        }
                    }
                    if (orig) ((void (*)(id, SEL, CGColorRef))orig)(selfObj, sel, cgColor);
                });
                if (!class_addMethod(CALayer.class, sel, imp, types)) orig = method_setImplementation(m, imp);
            }
        }
        {
            SEL sel = @selector(setShadowOpacity:);
            Method m = class_getInstanceMethod(CALayer.class, sel);
            if (m) {
                const char *types = method_getTypeEncoding(m);
                __block IMP orig = method_getImplementation(m);
                IMP imp = imp_implementationWithBlock(^(CALayer *selfObj, float opacity) {
                    if (!gThemeApplying) {
                        if (EeveeIsLightThemeActive()) {
                            if (opacity > 0.04f) {
                                if (NSThread.isMainThread) {
                                    UIView *owner = ownerViewForLayer(selfObj);
                                    BOOL prot = NO;
                                    if (owner && !isInsideOwnView(owner) && !isInSkippedContext(owner, &prot)) {
                                        BOOL isLibOrShadow = (getClassFlags(owner.class) & EeveeClsFlagHeaderOrShadow) != 0;
                                        CGSize vs = owner.bounds.size;
                                        CGSize ls = selfObj.bounds.size;
                                        CGFloat w = MAX(vs.width, ls.width);
                                        CGFloat h = MAX(vs.height, ls.height);
                                        if (isLibOrShadow || (w >= 60.0 && h >= 32.0 && h <= 260.0)) {
                                            objc_setAssociatedObject(selfObj, &kOrigShadowOpacityKey, @(opacity), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                                            opacity = 0.0f;
                                        }
                                    }
                                }
                            } else if (opacity <= 0.01f && NSThread.isMainThread) {
                                clearAssociatedObjectIfPresent(selfObj, &kOrigShadowOpacityKey);
                            }
                        } else if (opacity <= 0.01f &&
                                   atomic_load_explicit(&gHasEverAppliedLightTheme, memory_order_relaxed) &&
                                   NSThread.isMainThread) {
                            clearAssociatedObjectIfPresent(selfObj, &kOrigShadowOpacityKey);
                        }
                    }
                    if (orig) ((void (*)(id, SEL, float))orig)(selfObj, sel, opacity);
                });
                if (!class_addMethod(CALayer.class, sel, imp, types)) orig = method_setImplementation(m, imp);
            }
        }

        // 13. UINavigationBar.layoutSubviews & UIViewController.viewWillAppear:/viewDidAppear:
        swizzleVoidNoArg(UINavigationBar.class, @selector(layoutSubviews), ^(id selfObj) {
            if (gThemeApplying) return;
            if (!EeveeIsLightThemeActive() && !atomic_load_explicit(&gHasEverAppliedLightTheme, memory_order_relaxed)) return;
            UINavigationBar *nb = (UINavigationBar *)selfObj;
            BOOL prot = NO;
            if (!nb.window || isInsideOwnView(nb) || isInSkippedContext(nb, &prot)) return;
            BOOL prev = gThemeApplying;
            gThemeApplying = YES;
            applyThemeToNavigationBar(nb);
            gThemeApplying = prev;
        });

        {
            SEL sel = @selector(viewWillAppear:);
            Method m = class_getInstanceMethod(UIViewController.class, sel);
            if (m) {
                const char *types = method_getTypeEncoding(m);
                __block IMP orig = method_getImplementation(m);
                IMP imp = imp_implementationWithBlock(^(UIViewController *selfObj, BOOL animated) {
                    syncVCInterfaceStyle(selfObj);
                    if (orig) ((void (*)(id, SEL, BOOL))orig)(selfObj, sel, animated);
                    BOOL light = EeveeIsLightThemeActive();
                    if (!light && !atomic_load_explicit(&gHasEverAppliedLightTheme, memory_order_relaxed)) {
                        return;
                    }
                    if (!gThemeApplying && selfObj.isViewLoaded && selfObj.view) {
                        uint64_t gen = currentThemeGeneration();
                        NSNumber *vcGen = objc_getAssociatedObject(selfObj, &kVCThemeGenKey);
                        BOOL isPresentedSheet = (light && selfObj.presentingViewController != nil && !isProtectedDarkVC(selfObj));
                        if (isPresentedSheet || !vcGen || vcGen.unsignedLongLongValue != gen) {
                            objc_setAssociatedObject(selfObj, &kVCThemeGenKey, @(gen), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                            UIView *targetRoot = isPresentedSheet ? (enclosingSheetContainer(selfObj.view) ?: selfObj.view) : selfObj.view;
                            EeveeApplyThemeToSubtree(targetRoot);
                        }
                        if (isPresentedSheet) {
                            __weak UIViewController *wvc = selfObj;
                            dispatch_async(dispatch_get_main_queue(), ^{
                                UIViewController *svc = wvc;
                                if (!svc || !svc.isViewLoaded || !svc.view.window || !EeveeIsLightThemeActive()) return;
                                syncVCInterfaceStyle(svc);
                                UIView *targetRoot = enclosingSheetContainer(svc.view) ?: svc.view;
                                EeveeApplyThemeToSubtree(targetRoot);
                            });
                        }
                    }
                    [selfObj setNeedsStatusBarAppearanceUpdate];
                });
                if (!class_addMethod(UIViewController.class, sel, imp, types)) orig = method_setImplementation(m, imp);
            }
        }

        {
            SEL sel = @selector(viewDidAppear:);
            Method m = class_getInstanceMethod(UIViewController.class, sel);
            if (m) {
                const char *types = method_getTypeEncoding(m);
                __block IMP orig = method_getImplementation(m);
                IMP imp = imp_implementationWithBlock(^(UIViewController *selfObj, BOOL animated) {
                    if (orig) ((void (*)(id, SEL, BOOL))orig)(selfObj, sel, animated);
                    syncVCInterfaceStyle(selfObj);
                    BOOL light = EeveeIsLightThemeActive();
                    if (!light && !atomic_load_explicit(&gHasEverAppliedLightTheme, memory_order_relaxed)) {
                        return;
                    }
                    BOOL isPresentedSheet = (light && selfObj.presentingViewController != nil && !isProtectedDarkVC(selfObj));
                    if (!gThemeApplying && selfObj.isViewLoaded && selfObj.view) {
                        uint64_t gen = currentThemeGeneration();
                        NSNumber *vcGen = objc_getAssociatedObject(selfObj, &kVCThemeGenKey);
                        if (isPresentedSheet || !vcGen || vcGen.unsignedLongLongValue != gen) {
                            objc_setAssociatedObject(selfObj, &kVCThemeGenKey, @(gen), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                            UIView *targetRoot = isPresentedSheet ? (enclosingSheetContainer(selfObj.view) ?: selfObj.view) : selfObj.view;
                            EeveeApplyThemeToSubtree(targetRoot);
                        }
                    }
                    [selfObj setNeedsStatusBarAppearanceUpdate];
                    if (isPresentedSheet) {
                        __weak UIViewController *wvc = selfObj;
                        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.10 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                            UIViewController *svc = wvc;
                            if (!svc || !svc.isViewLoaded || !svc.view.window || !EeveeIsLightThemeActive()) return;
                            syncVCInterfaceStyle(svc);
                            UIView *targetRoot = enclosingSheetContainer(svc.view) ?: svc.view;
                            EeveeApplyThemeToSubtree(targetRoot);
                        });
                    }
                });
                if (!class_addMethod(UIViewController.class, sel, imp, types)) orig = method_setImplementation(m, imp);
            }
        }

        // 14. UIView.didMoveToWindow & didMoveToSuperview (Bidirectional + per-frame topology invalidation)
        swizzleVoidNoArg(UIView.class, @selector(didMoveToWindow), ^(id selfObj) {
            UIView *v = (UIView *)selfObj;
            if (NSThread.isMainThread) {
                invalidateFrameCacheForView(v);
            }
            if (gThemeApplying || !v.window) return;
            BOOL light = EeveeIsLightThemeActive();
            if (!light && !atomic_load_explicit(&gHasEverAppliedLightTheme, memory_order_relaxed)) return;
            if (isInsideOwnView(v)) return;
            if (light) {
                EeveeApplyThemeToSingleView(v);
            } else {
                NSNumber *vGen = objc_getAssociatedObject(v, &kViewThemeGenKey);
                if (vGen && vGen.unsignedLongLongValue != currentThemeGeneration()) {
                    EeveeApplyThemeToSingleView(v);
                }
            }
        });
        swizzleVoidNoArg(UIView.class, @selector(didMoveToSuperview), ^(id selfObj) {
            if (NSThread.isMainThread &&
                (EeveeIsLightThemeActive() || atomic_load_explicit(&gHasEverAppliedLightTheme, memory_order_relaxed))) {
                invalidateFrameCacheForView((UIView *)selfObj);
            }
        });

        // 14B. UICollectionViewCell.layoutSubviews & prepareForReuse:
        // Re-sync dark/tinted promo cards once AutoLayout settles their real bounds (prevents zero-bounds didMoveToWindow
        // passes from leaving labels/buttons black over dark "Made For You" / promo card backgrounds).
        swizzleVoidNoArg(UICollectionViewCell.class, @selector(layoutSubviews), ^(id selfObj) {
            if (!EeveeIsLightThemeActive() || gThemeApplying || !NSThread.isMainThread) return;
            UICollectionViewCell *cell = (UICollectionViewCell *)selfObj;
            if (!cell.window) return;
            CGSize cs = cell.bounds.size;
            BOOL isPromoCardSize = (cs.width >= 180.0 && cs.height >= 96.0 && cs.height < cell.window.bounds.size.height * 0.52);
            BOOL isFilterChipSize = (cs.width >= 26.0 && cs.width <= 240.0 && cs.height >= 24.0 && cs.height <= 46.0);
            if (!isPromoCardSize && !isFilterChipSize) return;
            if (isInsideOwnView(cell) || isInsideSheetContainer(cell)) return;
            uint64_t gen = currentThemeGeneration();
            int rw = (int)llround(cs.width);
            int rh = (int)llround(cs.height);
            NSDictionary *prevKey = objc_getAssociatedObject(cell, &kCellLayoutSyncKey);
            if (prevKey &&
                [prevKey[@"g"] unsignedLongLongValue] == gen &&
                [prevKey[@"w"] intValue] == rw &&
                [prevKey[@"h"] intValue] == rh) {
                return;
            }
            BOOL prot = NO;
            if (isInSkippedContext(cell, &prot)) return;
            objc_setAssociatedObject(cell, &kCellLayoutSyncKey, @{
                @"g": @(gen),
                @"w": @(rw),
                @"h": @(rh),
            }, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            if ((isPromoCardSize && cellHasDarkOrColoredPromoSurface(cell)) ||
                (isFilterChipSize && viewContainsLabel(cell))) {
                [CATransaction begin];
                [CATransaction setDisableActions:YES];
                EeveeApplyThemeToSubtree(cell);
                [CATransaction commit];
            }
        });
        swizzleVoidNoArg(UICollectionViewCell.class, @selector(prepareForReuse), ^(id selfObj) {
            if (!NSThread.isMainThread) return;
            UICollectionViewCell *cell = (UICollectionViewCell *)selfObj;
            invalidateFrameCacheForView(cell);
            clearAssociatedObjectIfPresent(cell, &kCellLayoutSyncKey);
            clearAssociatedObjectIfPresent(cell, &kSampledCardBgCacheKey);
            clearAssociatedObjectIfPresent(cell, &kLastSyncedCardContentsKey);
        });

        // 15. UIViewController.preferredStatusBarStyle (plus dynamic subclass swizzling in syncVCInterfaceStyle)
        {
            SEL sel = @selector(preferredStatusBarStyle);
            Method m = class_getInstanceMethod(UIViewController.class, sel);
            if (m) {
                const char *types = method_getTypeEncoding(m);
                __block IMP orig = method_getImplementation(m);
                IMP imp = imp_implementationWithBlock(^UIStatusBarStyle(UIViewController *selfObj) {
                    if (EeveeIsLightThemeActive() && !isStatusBarProtectedDarkVC(selfObj)) {
                        if (@available(iOS 13.0, *)) {
                            return UIStatusBarStyleDarkContent;
                        }
                    }
                    return orig ? ((UIStatusBarStyle (*)(id, SEL))orig)(selfObj, sel) : UIStatusBarStyleLightContent;
                });
                if (!class_addMethod(UIViewController.class, sel, imp, types)) orig = method_setImplementation(m, imp);
                gBaseStatusBarStyleIMP = imp;
            }
        }

        // 13B. UIViewController.viewDidLoad (pre-whiten root splash/page background before first frame commits).
        // Never mutate vc.overrideUserInterfaceStyle inside viewDidLoad: subclasses invoke [super viewDidLoad]
        // before adding subviews, and synchronous _traitCollectionDidChange: callbacks (e.g. Spotify's side drawer)
        // can activate AutoLayout constraints on unparented subviews and abort with NSGenericException.
        {
            SEL sel = @selector(viewDidLoad);
            Method m = class_getInstanceMethod(UIViewController.class, sel);
            if (m) {
                const char *types = method_getTypeEncoding(m);
                __block IMP orig = method_getImplementation(m);
                IMP imp = imp_implementationWithBlock(^(UIViewController *selfObj) {
                    BOOL onMain = NSThread.isMainThread;
                    if (onMain) gInViewDidLoadDepth++;
                    @try {
                        if (orig) ((void (*)(id, SEL))orig)(selfObj, sel);
                        if (!onMain || !EeveeIsLightThemeActive() || gThemeApplying) return;
                        UIViewController *vc = selfObj;
                        if (!vc.isViewLoaded || !vc.view || isInsideOwnView(vc.view)) return;
                        if (isNativeAdaptiveSettingsVC(vc) || isProtectedDarkVC(vc)) return;
                        UIView *rv = vc.view;
                        if (rv.backgroundColor && !isLayerInterceptedBG(rv.layer)) {
                            BOOL prev = gThemeApplying;
                            gThemeApplying = YES;
                            UIColor *mapped = mapDarkBgToLight(rv.backgroundColor, rv);
                            if (mapped) {
                                if (!objc_getAssociatedObject(rv, &kOrigBgColorKey)) {
                                    objc_setAssociatedObject(rv, &kOrigBgColorKey, rv.backgroundColor, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                                }
                                rv.backgroundColor = mapped;
                            }
                            gThemeApplying = prev;
                        }
                    } @finally {
                        if (onMain && gInViewDidLoadDepth > 0) gInViewDidLoadDepth--;
                    }
                });
                if (!class_addMethod(UIViewController.class, sel, imp, types)) orig = method_setImplementation(m, imp);
            }
        }

        // 16. Live OS Dark/Light detection & bidirectional pre-display cold-launch synchronization
        {
            SEL sel = @selector(initWithFrame:);
            Method m = class_getInstanceMethod(UIWindow.class, sel);
            if (m) {
                const char *types = method_getTypeEncoding(m);
                __block IMP orig = method_getImplementation(m);
                IMP imp = imp_implementationWithBlock(^UIWindow *(UIWindow *selfObj, CGRect frame) {
                    UIWindow *w = orig ? ((UIWindow *(*)(id, SEL, CGRect))orig)(selfObj, sel, frame) : selfObj;
                    if (w && NSThread.isMainThread && !gThemeApplying && isNormalAppWindow(w)) {
                        BOOL wasLight = EeveeIsLightThemeActive();
                        BOOL nowLight = computeShouldUseLightThemeForWindow(EeveeGetAppearanceMode(), w);
                        BOOL flipped = (nowLight != wasLight);
                        if (flipped) {
                            atomic_store_explicit(&gIsLightTheme, nowLight ? true : false, memory_order_relaxed);
                            bumpThemeGeneration();
                        }
                        if (nowLight) markLightThemeApplied();
                        if (nowLight || flipped) {
                            syncWindowBackground(w);
                        }
                    }
                    return w;
                });
                if (!class_addMethod(UIWindow.class, sel, imp, types)) orig = method_setImplementation(m, imp);
            }
        }
        if (@available(iOS 13.0, *)) {
            SEL sel = @selector(initWithWindowScene:);
            Method m = class_getInstanceMethod(UIWindow.class, sel);
            if (m) {
                const char *types = method_getTypeEncoding(m);
                __block IMP orig = method_getImplementation(m);
                IMP imp = imp_implementationWithBlock(^UIWindow *(UIWindow *selfObj, UIWindowScene *windowScene) {
                    UIWindow *w = orig ? ((UIWindow *(*)(id, SEL, UIWindowScene *))orig)(selfObj, sel, windowScene) : selfObj;
                    if (w && NSThread.isMainThread && !gThemeApplying && isNormalAppWindow(w)) {
                        BOOL wasLight = EeveeIsLightThemeActive();
                        BOOL nowLight = computeShouldUseLightThemeForWindow(EeveeGetAppearanceMode(), w);
                        BOOL flipped = (nowLight != wasLight);
                        if (flipped) {
                            atomic_store_explicit(&gIsLightTheme, nowLight ? true : false, memory_order_relaxed);
                            bumpThemeGeneration();
                        }
                        if (nowLight) markLightThemeApplied();
                        if (nowLight || flipped) {
                            syncWindowBackground(w);
                        }
                    }
                    return w;
                });
                if (!class_addMethod(UIWindow.class, sel, imp, types)) orig = method_setImplementation(m, imp);
            }
        }
        {
            SEL sel = @selector(makeKeyAndVisible);
            Method m = class_getInstanceMethod(UIWindow.class, sel);
            if (m) {
                const char *types = method_getTypeEncoding(m);
                __block IMP orig = method_getImplementation(m);
                IMP imp = imp_implementationWithBlock(^(UIWindow *selfObj) {
                    prepareWindowBeforeDisplay(selfObj);
                    if (orig) ((void (*)(id, SEL))orig)(selfObj, sel);
                    if (EeveeIsLightThemeActive() || atomic_load_explicit(&gHasEverAppliedLightTheme, memory_order_relaxed)) {
                        prepareWindowBeforeDisplay(selfObj);
                    }
                });
                if (!class_addMethod(UIWindow.class, sel, imp, types)) orig = method_setImplementation(m, imp);
            }
        }
        {
            SEL sel = @selector(setRootViewController:);
            Method m = class_getInstanceMethod(UIWindow.class, sel);
            if (m) {
                const char *types = method_getTypeEncoding(m);
                __block IMP orig = method_getImplementation(m);
                IMP imp = imp_implementationWithBlock(^(UIWindow *selfObj, UIViewController *vc) {
                    BOOL flipped = NO;
                    if (isNormalAppWindow(selfObj) && NSThread.isMainThread && !gThemeApplying) {
                        BOOL wasLight = EeveeIsLightThemeActive();
                        BOOL nowLight = computeShouldUseLightThemeForWindow(EeveeGetAppearanceMode(), selfObj);
                        flipped = (nowLight != wasLight);
                        if (flipped) {
                            atomic_store_explicit(&gIsLightTheme, nowLight ? true : false, memory_order_relaxed);
                            bumpThemeGeneration();
                        }
                        if (nowLight) markLightThemeApplied();
                        if (nowLight || flipped) {
                            syncWindowBackground(selfObj);
                        }
                        if (vc && vc.isViewLoaded && vc.view) {
                            syncVCInterfaceStyle(vc);
                            if (EeveeIsLightThemeActive() || flipped) {
                                [CATransaction begin];
                                [CATransaction setDisableActions:YES];
                                EeveeApplyThemeToSubtree(vc.view);
                                [CATransaction commit];
                            }
                        }
                    }
                    if (orig) ((void (*)(id, SEL, UIViewController *))orig)(selfObj, sel, vc);
                    if (isNormalAppWindow(selfObj) && NSThread.isMainThread && !gThemeApplying &&
                        (EeveeIsLightThemeActive() || flipped)) {
                        prepareWindowBeforeDisplay(selfObj);
                    }
                });
                if (!class_addMethod(UIWindow.class, sel, imp, types)) orig = method_setImplementation(m, imp);
            }
        }
        {
            SEL sel = @selector(setHidden:);
            Method m = class_getInstanceMethod(UIWindow.class, sel);
            if (m) {
                const char *types = method_getTypeEncoding(m);
                __block IMP orig = method_getImplementation(m);
                IMP imp = imp_implementationWithBlock(^(UIWindow *selfObj, BOOL hidden) {
                    if (!hidden) {
                        prepareWindowBeforeDisplay(selfObj);
                    }
                    if (orig) ((void (*)(id, SEL, BOOL))orig)(selfObj, sel, hidden);
                    if (!hidden && (EeveeIsLightThemeActive() || atomic_load_explicit(&gHasEverAppliedLightTheme, memory_order_relaxed))) {
                        prepareWindowBeforeDisplay(selfObj);
                    }
                });
                if (!class_addMethod(UIWindow.class, sel, imp, types)) orig = method_setImplementation(m, imp);
            }
        }
        {
            SEL sel = @selector(traitCollectionDidChange:);
            Method m = class_getInstanceMethod(UIWindow.class, sel);
            if (m) {
                const char *types = method_getTypeEncoding(m);
                __block IMP orig = method_getImplementation(m);
                IMP imp = imp_implementationWithBlock(^(id selfObj, id prevTraits) {
                    if (orig) ((void (*)(id, SEL, id))orig)(selfObj, sel, prevTraits);
                    dispatch_async(dispatch_get_main_queue(), ^{
                        syncSystemThemeIfChanged(YES);
                    });
                });
                if (!class_addMethod(UIWindow.class, sel, imp, types)) orig = method_setImplementation(m, imp);
            }
        }

        if (@available(iOS 13.0, *)) {
            // queue:nil runs synchronously on the posting thread BEFORE scene:willConnectToSession: commits frame 0!
            [NSNotificationCenter.defaultCenter addObserverForName:UISceneWillConnectNotification
                                                            object:nil
                                                             queue:nil
                                                        usingBlock:^(NSNotification *note) {
                if (!NSThread.isMainThread) return;
                UIScene *scene = note.object;
                if ([scene isKindOfClass:UIWindowScene.class]) {
                    UIWindowScene *ws = (UIWindowScene *)scene;
                    UIUserInterfaceStyle st = ws.traitCollection.userInterfaceStyle;
                    BOOL flipped = NO;
                    if (st == UIUserInterfaceStyleLight || st == UIUserInterfaceStyleDark) {
                        persistObservedSystemStyle(st);
                        if (EeveeGetAppearanceMode() == 0) {
                            BOOL nowLight = (st == UIUserInterfaceStyleLight);
                            if (nowLight != EeveeIsLightThemeActive()) {
                                flipped = YES;
                                atomic_store_explicit(&gIsLightTheme, nowLight ? true : false, memory_order_relaxed);
                                bumpThemeGeneration();
                            }
                        }
                    }
                    if (EeveeIsLightThemeActive() || flipped) {
                        if (EeveeIsLightThemeActive()) markLightThemeApplied();
                        for (UIWindow *w in ws.windows) {
                            prepareWindowBeforeDisplay(w);
                        }
                    }
                }
            }];
        }

        [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationDidFinishLaunchingNotification
                                                        object:nil
                                                         queue:NSOperationQueue.mainQueue
                                                    usingBlock:^(NSNotification *note) {
            (void)note;
            BOOL wasLight = EeveeIsLightThemeActive();
            BOOL nowLight = computeShouldUseLightTheme(EeveeGetAppearanceMode());
            BOOL flipped = (nowLight != wasLight);
            atomic_store_explicit(&gIsLightTheme, nowLight ? true : false, memory_order_relaxed);
            if (nowLight || flipped || (!nowLight && atomic_load_explicit(&gHasEverAppliedLightTheme, memory_order_relaxed))) {
                if (nowLight) markLightThemeApplied();
                bumpThemeGeneration();
                EeveeRefreshThemeAcrossAllWindows(NO);
            }
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.9 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                syncSystemThemeIfChanged(NO);
                if (EeveeIsLightThemeActive()) EeveeRefreshThemeAcrossAllWindows(NO);
            });
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.4 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                syncSystemThemeIfChanged(NO);
                if (EeveeIsLightThemeActive()) EeveeRefreshThemeAcrossAllWindows(NO);
            });
        }];

        [NSNotificationCenter.defaultCenter addObserverForName:UIWindowDidBecomeVisibleNotification
                                                        object:nil
                                                         queue:NSOperationQueue.mainQueue
                                                    usingBlock:^(NSNotification *note) {
            (void)note;
            syncSystemThemeIfChanged(NO);
            if (EeveeIsLightThemeActive()) {
                EeveeRefreshThemeAcrossAllWindows(NO);
            }
        }];

        [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationDidBecomeActiveNotification
                                                        object:nil
                                                         queue:NSOperationQueue.mainQueue
                                                    usingBlock:^(NSNotification *note) {
            (void)note;
            syncSystemThemeIfChanged(NO);
        }];
    });
}

void EeveeInstallAdaptiveTheme(NSInteger mode) {
    if (mode < 0 || mode > 2) mode = 0;
    atomic_store_explicit(&gAppearanceMode, (int)mode, memory_order_relaxed);
    BOOL light = computeShouldUseLightTheme(mode);
    if (light) markLightThemeApplied();
    atomic_store_explicit(&gIsLightTheme, light ? true : false, memory_order_relaxed);
    installAdaptiveThemeHooksOnce();
    if (light) {
        bumpThemeGeneration();
        dispatch_async(dispatch_get_main_queue(), ^{
            EeveeRefreshThemeAcrossAllWindows(NO);
        });
    }
}

void EeveeSetLiquidGlassTabBarActive(BOOL active) {
    atomic_store_explicit(&gLiquidGlassTabBarActive, active ? true : false, memory_order_relaxed);
}

void EeveeSetLiquidGlassNowPlayingBarActive(BOOL active) {
    atomic_store_explicit(&gLiquidGlassNowPlayingBarActive, active ? true : false, memory_order_relaxed);
}

void EeveeSetAppearanceMode(NSInteger mode, BOOL animated) {
    if (mode < 0 || mode > 2) mode = 0;
    atomic_store_explicit(&gAppearanceMode, (int)mode, memory_order_relaxed);
    installAdaptiveThemeHooksOnce();
    BOOL nowLight = computeShouldUseLightTheme(mode);
    if (nowLight) markLightThemeApplied();
    atomic_store_explicit(&gIsLightTheme, nowLight ? true : false, memory_order_relaxed);
    bumpThemeGeneration();
    dispatch_async(dispatch_get_main_queue(), ^{
        EeveeRefreshThemeAcrossAllWindows(animated);
    });
}
