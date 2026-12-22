#import <UIKit/UIKit.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import "Tweak.h"

UIImage *EeveeRenderTemplate(UIView *view) {
    if (!view) return nil;
    CGSize size = view.bounds.size;
    if (!isfinite(size.width) || !isfinite(size.height) || size.width < 2 || size.height < 2) return nil;
    UIImage *image = [[[UIGraphicsImageRenderer alloc] initWithSize:size] imageWithActions:^(UIGraphicsImageRendererContext *context) {
        [view.layer renderInContext:context.CGContext];
    }];
    CGImageRef cg = image.CGImage;
    if (!cg) return nil;
    size_t width = CGImageGetWidth(cg), height = CGImageGetHeight(cg);
    if (width == 0 || height == 0 || width > 4096 || height > 4096) return nil;
    NSMutableData *alpha = [NSMutableData dataWithLength:width * height];
    if (!alpha) return nil;
    CGContextRef context = CGBitmapContextCreate(alpha.mutableBytes, width, height, 8, width, NULL, (CGBitmapInfo)kCGImageAlphaOnly);
    if (!context) return nil;
    CGContextDrawImage(context, CGRectMake(0, 0, width, height), cg);
    CGContextRelease(context);
    const uint8_t *bytes = alpha.bytes;
    for (size_t i = 0; i < alpha.length; i++) {
        if (bytes[i] > 16) return [image imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
    }
    return nil;
}

UIImage *EeveeEncoreIconImage(UIView *live, BOOL active) {
    if (!live) return nil;
    CGSize size = live.bounds.size;
    Ivar ivar = class_getInstanceVariable(live.class, "icon");
    const char *type = ivar ? ivar_getTypeEncoding(ivar) : NULL;
    id icon = type && type[0] == '@' ? object_getIvar(live, ivar) : nil;
    Class viewClass = NSClassFromString(@"SPTEncoreIconView");
    if (!icon || !viewClass || !isfinite(size.width) || !isfinite(size.height) || size.width < 2 || size.height < 2) return nil;
    if (![viewClass instancesRespondToSelector:@selector(initWithIcon:)]) return nil;

    typedef UIView * __attribute__((ns_returns_retained)) (*EeveeInitWithIconFn)(id __attribute__((ns_consumed)), SEL, id);
    UIView *view = ((EeveeInitWithIconFn)objc_msgSend)([viewClass alloc], @selector(initWithIcon:), icon);
    if (!view) return nil;
    view.frame = (CGRect){CGPointZero, size};
    SEL setters[] = {@selector(setForegroundColor:), NSSelectorFromString(@"setActiveForegroundColor:")};
    for (int i = 0; i < 2; i++) {
        if ([view respondsToSelector:setters[i]]) ((void (*)(id, SEL, id))objc_msgSend)(view, setters[i], UIColor.whiteColor);
    }
    SEL setActive = NSSelectorFromString(@"setIsActive:");
    if ([view respondsToSelector:setActive]) ((void (*)(id, SEL, BOOL))objc_msgSend)(view, setActive, active);
    [view layoutIfNeeded];
    return EeveeRenderTemplate(view);
}

// A control is pressed through the actions registered on it, which is what UIKit runs after a real touch.
// Gesture recognizers are never replayed: invoking a recognizer's target-action pairs directly, with no
// gesture state cycle, drives the target's machinery in states real input never produces. Replaying a
// Spotify tab item's tap recognizer ran the tab container's interaction-event fan-out and installed a
// SwiftUI page's bare hosting controller into SPNavigationController, tripping its page-controller
// assertion (SPNavigationController.swift:488). The tap recognizer a button carries also belongs to the
// system's own machinery (pointer, focus, menus); replaying it never reaches the control's actions.
static BOOL EeveePressControl(UIControl *control) {
    UIControlEvents registered = control.allControlEvents;
    if (!control.enabled || !(registered & (UIControlEventTouchUpInside | UIControlEventPrimaryActionTriggered))) return NO;
    [control sendActionsForControlEvents:UIControlEventTouchUpInside | UIControlEventPrimaryActionTriggered];
    return YES;
}

// Presses the first UIControl in the view's subtree through its registered actions.
// Despite the name this no longer synthesizes taps: tab selection does not use it at
// all (GlassTabBar selects through the container's selectedViewController setter),
// and the remaining callers forward presses to stock controls, which are UIControls.
// Returns NO when the subtree contains no control.
BOOL EeveeFireTap(UIView *root) {
    if (!root) return NO;
    if ([root isKindOfClass:UIControl.class]) {
        [(UIControl *)root sendActionsForControlEvents:UIControlEventTouchUpInside | UIControlEventPrimaryActionTriggered];
        return YES;
    }
    NSMutableArray<UIView *> *queue = [NSMutableArray arrayWithObject:root];
    while (queue.count) {
        UIView *view = queue.firstObject;
        [queue removeObjectAtIndex:0];
        [queue addObjectsFromArray:view.subviews];
        if ([view isKindOfClass:UIControl.class] && EeveePressControl((UIControl *)view)) return YES;
        if ([view isKindOfClass:UIControl.class] && view != root) {
            [(UIControl *)view sendActionsForControlEvents:UIControlEventTouchUpInside];
            return YES;
        }
    }
    return NO;
}

static char kColorSinkKey;

// Instance-only subclass of the view's layer, so Spotify's later repaints (UIView or CALayer setter) land in the sink.
BOOL EeveeInterceptBackground(UIView *view, void (^sink)(UIColor *color)) {
    if (!view) return NO;
    CALayer *layer = view.layer;
    if (!layer) return NO;
    Class original = object_getClass(layer);
    NSString *originalName = NSStringFromClass(original);
    objc_setAssociatedObject(layer, &kColorSinkKey, sink, OBJC_ASSOCIATION_COPY_NONATOMIC);
    if ([originalName hasPrefix:@"EeveeBG_"]) return YES;
    if ([originalName containsString:@"."] || [originalName hasPrefix:@"NSKVONotifying_"]) return NO;

    NSString *name = [@"EeveeBG_" stringByAppendingString:originalName];
    Class subclass = NSClassFromString(name);
    if (!subclass) {
        subclass = objc_allocateClassPair(original, name.UTF8String, 0);
        if (!subclass) return NO;
        IMP setter = imp_implementationWithBlock(^(CALayer *self_, CGColorRef color) {
            void (^current)(UIColor *) = objc_getAssociatedObject(self_, &kColorSinkKey);
            if (current && color && CGColorGetAlpha(color) > 0.01) current([UIColor colorWithCGColor:color]);
            struct objc_super parent = {self_, original};
            ((void (*)(struct objc_super *, SEL, CGColorRef))objc_msgSendSuper)(&parent, @selector(setBackgroundColor:), current ? NULL : color);
        });
        class_addMethod(subclass, @selector(setBackgroundColor:), setter, "v@:^{CGColor=}");
        class_addMethod(subclass, @selector(class), imp_implementationWithBlock(^Class(id self_) { return original; }), "#@:");
        objc_registerClassPair(subclass);
    }
    CGColorRef existing = CGColorRetain(layer.backgroundColor);
    object_setClass(layer, subclass);
    layer.backgroundColor = existing;
    CGColorRelease(existing);
    return YES;
}

static char kPinsKey;

// Instance-only subclass that forces an object setter to a pinned value, e.g. keeping a label white when Spotify repaints it.
BOOL EeveePinSetter(id object, SEL setter, id value) {
    if (!object || !setter) return NO;
    Class current = object_getClass(object);
    NSString *currentName = NSStringFromClass(current);
    BOOL pinned = [currentName hasPrefix:@"EeveePin_"];
    if (!pinned && ([currentName containsString:@"."] || [currentName hasPrefix:@"NSKVONotifying_"] || [currentName hasPrefix:@"EeveeBG_"])) return NO;

    Class original = pinned ? class_getSuperclass(current) : current;
    Class subclass = current;
    if (!pinned) {
        NSString *name = [@"EeveePin_" stringByAppendingString:currentName];
        subclass = NSClassFromString(name);
        if (!subclass) {
            subclass = objc_allocateClassPair(original, name.UTF8String, 0);
            if (!subclass) return NO;
            class_addMethod(subclass, @selector(class), imp_implementationWithBlock(^Class(id self_) { return original; }), "#@:");
            objc_registerClassPair(subclass);
        }
    }

    Method own = NULL;
    unsigned int count = 0;
    Method *methods = class_copyMethodList(subclass, &count);
    for (unsigned int i = 0; i < count; i++) if (method_getName(methods[i]) == setter) own = methods[i];
    free(methods);
    if (!own) {
        NSString *key = NSStringFromSelector(setter);
        IMP imp = imp_implementationWithBlock(^(id self_, id incoming) {
            id forced = [objc_getAssociatedObject(self_, &kPinsKey) objectForKey:key];
            struct objc_super parent = {self_, original};
            ((void (*)(struct objc_super *, SEL, id))objc_msgSendSuper)(&parent, setter, forced ?: incoming);
        });
        class_addMethod(subclass, setter, imp, "v@:@");
    }

    NSMutableDictionary *pins = objc_getAssociatedObject(object, &kPinsKey) ?: [NSMutableDictionary dictionary];
    pins[NSStringFromSelector(setter)] = value;
    objc_setAssociatedObject(object, &kPinsKey, pins, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if (!pinned) object_setClass(object, subclass);
    ((void (*)(id, SEL, id))objc_msgSend)(object, setter, value);
    return YES;
}

static BOOL eeveeClassImplementsOwnMethod(Class cls, SEL sel) {
    unsigned int count = 0;
    Method *methods = class_copyMethodList(cls, &count);
    BOOL found = NO;
    for (unsigned int i = 0; i < count; i++) {
        if (method_getName(methods[i]) == sel) {
            found = YES;
            break;
        }
    }
    free(methods);
    return found;
}

static void eeveeHookVoidMethod(Class cls, SEL sel, void (^after)(id selfObj)) {
    if (!cls || !after) return;
    Method m = class_getInstanceMethod(cls, sel);
    if (!m) return;
    const char *types = method_getTypeEncoding(m);
    if (eeveeClassImplementsOwnMethod(cls, sel)) {
        __block IMP orig = method_getImplementation(m);
        IMP imp = imp_implementationWithBlock(^(id selfObj) {
            if (orig) ((void (*)(id, SEL))orig)(selfObj, sel);
            after(selfObj);
        });
        orig = method_setImplementation(m, imp);
    } else {
        Class superCls = class_getSuperclass(cls);
        IMP imp = imp_implementationWithBlock(^(id selfObj) {
            struct objc_super sup = { selfObj, superCls };
            ((void (*)(struct objc_super *, SEL))objc_msgSendSuper)(&sup, sel);
            after(selfObj);
        });
        class_addMethod(cls, sel, imp, types);
    }
}

static void eeveeHookViewArgMethod(Class cls, SEL sel, void (^after)(id selfObj, UIView *arg)) {
    if (!cls || !after) return;
    Method m = class_getInstanceMethod(cls, sel);
    if (!m) return;
    const char *types = method_getTypeEncoding(m);
    if (eeveeClassImplementsOwnMethod(cls, sel)) {
        __block IMP orig = method_getImplementation(m);
        IMP imp = imp_implementationWithBlock(^(id selfObj, UIView *arg) {
            if (orig) ((void (*)(id, SEL, UIView *))orig)(selfObj, sel, arg);
            after(selfObj, arg);
        });
        orig = method_setImplementation(m, imp);
    } else {
        Class superCls = class_getSuperclass(cls);
        IMP imp = imp_implementationWithBlock(^(id selfObj, UIView *arg) {
            struct objc_super sup = { selfObj, superCls };
            ((void (*)(struct objc_super *, SEL, UIView *))objc_msgSendSuper)(&sup, sel, arg);
            after(selfObj, arg);
        });
        class_addMethod(cls, sel, imp, types);
    }
}

static void eeveeHookBoolArgMethod(Class cls, SEL sel, void (^after)(id selfObj, BOOL arg)) {
    if (!cls || !after) return;
    Method m = class_getInstanceMethod(cls, sel);
    if (!m) return;
    const char *types = method_getTypeEncoding(m);
    if (eeveeClassImplementsOwnMethod(cls, sel)) {
        __block IMP orig = method_getImplementation(m);
        IMP imp = imp_implementationWithBlock(^(id selfObj, BOOL arg) {
            if (orig) ((void (*)(id, SEL, BOOL))orig)(selfObj, sel, arg);
            after(selfObj, arg);
        });
        orig = method_setImplementation(m, imp);
    } else {
        Class superCls = class_getSuperclass(cls);
        IMP imp = imp_implementationWithBlock(^(id selfObj, BOOL arg) {
            struct objc_super sup = { selfObj, superCls };
            ((void (*)(struct objc_super *, SEL, BOOL))objc_msgSendSuper)(&sup, sel, arg);
            after(selfObj, arg);
        });
        class_addMethod(cls, sel, imp, types);
    }
}

static BOOL gTabBarLaunchHooksInstalled = NO;

void EeveeInstallTabBarLaunchHooks(void (^onWindow)(UIView *stock),
                                   void (^onSubview)(UIView *stock, UIView *subview),
                                   void (^onCompactLayout)(UIView *compactView)) {
    if (gTabBarLaunchHooksInstalled) return;
    Class tabBarCls = NSClassFromString(@"_TtC23NavigationUI_TabBarImpl10TabBarView");
    if (!tabBarCls) return;
    gTabBarLaunchHooksInstalled = YES;

    void (^windowBlock)(UIView *) = [onWindow copy];
    void (^subviewBlock)(UIView *, UIView *) = [onSubview copy];
    void (^compactBlock)(UIView *) = [onCompactLayout copy];

    eeveeHookVoidMethod(tabBarCls, @selector(didMoveToWindow), ^(id selfObj) {
        if (windowBlock && [selfObj isKindOfClass:UIView.class]) {
            windowBlock((UIView *)selfObj);
        }
    });
    eeveeHookViewArgMethod(tabBarCls, @selector(didAddSubview:), ^(id selfObj, UIView *subview) {
        if (subviewBlock && [selfObj isKindOfClass:UIView.class] && subview) {
            subviewBlock((UIView *)selfObj, subview);
        }
    });

    Class compactCls = NSClassFromString(@"_TtC23NavigationUI_TabBarImpl17TabBarCompactView");
    if (compactCls && compactBlock) {
        eeveeHookVoidMethod(compactCls, @selector(layoutSubviews), ^(id selfObj) {
            if ([selfObj isKindOfClass:UIView.class]) {
                compactBlock((UIView *)selfObj);
            }
        });
    }
}

static BOOL gNowPlayingBarAppearHookInstalled = NO;

void EeveeInstallNowPlayingBarAppearHook(void (^onWillAppear)(UIViewController *container)) {
    if (gNowPlayingBarAppearHookInstalled) return;
    Class containerCls = NSClassFromString(@"_TtC18NowPlaying_BarImpl36NowPlayingBarContainerViewController");
    if (!containerCls || !onWillAppear) return;
    gNowPlayingBarAppearHookInstalled = YES;

    void (^appearBlock)(UIViewController *) = [onWillAppear copy];
    eeveeHookBoolArgMethod(containerCls, @selector(viewWillAppear:), ^(id selfObj, BOOL animated) {
        (void)animated;
        if ([selfObj isKindOfClass:UIViewController.class]) {
            appearBlock((UIViewController *)selfObj);
        }
    });
}

static BOOL gStatusBannerHookInstalled = NO;

void EeveeInstallStatusBannerHook(void (^onLayout)(UIView *banner)) {
    if (gStatusBannerHookInstalled || !onLayout) return;
    Class bannerCls = NSClassFromString(@"LimitedExperienceIndicator_MessageBarRuntime.LimitedExperienceIndicatorBar");
    if (!bannerCls) {
        bannerCls = NSClassFromString(@"_TtC42LimitedExperienceIndicator_MessageBarRuntime29LimitedExperienceIndicatorBar");
    }
    if (!bannerCls) return;
    gStatusBannerHookInstalled = YES;

    void (^layoutBlock)(UIView *) = [onLayout copy];
    eeveeHookVoidMethod(bannerCls, @selector(layoutSubviews), ^(id selfObj) {
        if ([selfObj isKindOfClass:UIView.class]) {
            layoutBlock((UIView *)selfObj);
        }
    });
    eeveeHookVoidMethod(bannerCls, @selector(didMoveToWindow), ^(id selfObj) {
        if ([selfObj isKindOfClass:UIView.class]) {
            layoutBlock((UIView *)selfObj);
        }
    });
}
