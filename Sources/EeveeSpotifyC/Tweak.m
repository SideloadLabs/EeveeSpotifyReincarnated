#import <Orion/Orion.h>
#import <Foundation/Foundation.h>
#import <objc/message.h>
#import "Tweak.h"

#if THEOS_PACKAGE_SCHEME_ROOTHIDE
#import <roothide.h>
#else
#import <libroot.h>
#endif

NSString *EeveeJBRootPath(NSString *path) {
#if THEOS_PACKAGE_SCHEME_ROOTHIDE
    return jbroot(path);
#else
    return JBROOT_PATH_NSSTRING(path);
#endif
}

void EeveeSBInvokeSeekDouble(id target, SEL selector, double argument) {
    if (!target || !selector) return;
    typedef id (*SeekFn)(id, SEL, double);
    SeekFn fn = (SeekFn)objc_msgSend;
    (void)fn(target, selector, argument);
}

void EeveeSBInvokeSeekInteger(id target, SEL selector, long long argument) {
    if (!target || !selector) return;
    typedef id (*SeekIntFn)(id, SEL, long long);
    SeekIntFn fn = (SeekIntFn)objc_msgSend;
    (void)fn(target, selector, argument);
}

BOOL EeveeInvokeSeekEsperanto(id target, double positionSeconds) {
    if (!target) return NO;
    // Verified on Spotify 9.2.6: -[SPTEsperantoPlayer seekTo:] forwards to
    // seekTo:relative:options:creatorTimestampPositionMs: with relative=0, options=nil, creator=-1.0.
    SEL singleSel = NSSelectorFromString(@"seekTo:");
    if ([target respondsToSelector:singleSel]) {
        typedef id (*Seek1Fn)(id, SEL, double);
        Seek1Fn fn = (Seek1Fn)objc_msgSend;
        (void)fn(target, singleSel, positionSeconds);
        return YES;
    }
    SEL fourSel = NSSelectorFromString(@"seekTo:relative:options:creatorTimestampPositionMs:");
    if ([target respondsToSelector:fourSel]) {
        typedef id (*Seek4Fn)(id, SEL, double, long long, id, double);
        Seek4Fn fn = (Seek4Fn)objc_msgSend;
        // creatorTimestampPositionMs MUST be -1.0 (unset); passing 0.0 seeks to 0:00!
        (void)fn(target, fourSel, positionSeconds, 0, nil, -1.0);
        return YES;
    }
    return NO;
}

BOOL EeveeInvokeSkipEsperanto(id target, BOOL nextTrack) {
    if (!target) return NO;
    SEL sel = NSSelectorFromString(
        nextTrack
            ? @"skipToNextTrackWithOptions:track:loggingParams:"
            : @"skipToPreviousTrackWithOptions:track:loggingParams:"
    );
    if (![target respondsToSelector:sel]) return NO;
    typedef id (*Skip3Fn)(id, SEL, id, id, id);
    Skip3Fn fn = (Skip3Fn)objc_msgSend;
    (void)fn(target, sel, nil, nil, nil);
    return YES;
}

BOOL EeveeSetMainInfoValue(NSString *key, id value) {
    @try {
        id info = (__bridge id)CFBundleGetInfoDictionary(CFBundleGetMainBundle());
        if (![info isKindOfClass:NSMutableDictionary.class]) return NO;
        [(NSMutableDictionary *)info setObject:value forKey:key];
        return [[NSBundle.mainBundle objectForInfoDictionaryKey:key] isEqual:value];
    } @catch (NSException *e) {
        return NO;
    }
}

static void writeDebugLog(NSString *message) {
    NSString *logPath = [NSTemporaryDirectory() stringByAppendingPathComponent:@"eeveespotify_debug.log"];
    NSString *timestamp = [[NSDate date] description];
    NSString *logMessage = [NSString stringWithFormat:@"[%@] %@\n", timestamp, message];

    if ([[NSFileManager defaultManager] fileExistsAtPath:logPath]) {
        NSFileHandle *fileHandle = [NSFileHandle fileHandleForWritingAtPath:logPath];
        [fileHandle seekToEndOfFile];
        [fileHandle writeData:[logMessage dataUsingEncoding:NSUTF8StringEncoding]];
        [fileHandle closeFile];
    } else {
        [logMessage writeToFile:logPath atomically:YES encoding:NSUTF8StringEncoding error:nil];
    }
}

__attribute__((constructor)) static void init() {
    @try {
        NSLog(@"[EeveeSpotify] Initializing tweak...");

        // Initialize Orion - do not remove this line.
        orion_init();

        NSLog(@"[EeveeSpotify] Tweak initialized successfully");
        // Custom initialization code goes here.
    }
    @catch (NSException *exception) {
        NSString *errorMsg = [NSString stringWithFormat:@"ERROR: Failed to initialize tweak: %@, Reason: %@", exception, [exception reason]];
        NSLog(@"[EeveeSpotify] %@", errorMsg);
        writeDebugLog(errorMsg);
    }
}
