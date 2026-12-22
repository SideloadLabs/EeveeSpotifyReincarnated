#pragma once
#import <Foundation/Foundation.h>
#import "OfflineLimits.h"

// Assess only the observed local setup. This does not establish track authorization.
static inline NSDictionary *SAPAssessNativeSetup(NSDictionary *state, BOOL valid) {
    BOOL quota = valid && [state[@"music_limit"] longLongValue] >= SAPMinimumTrackLimit &&
        [state[@"music_duration_seconds"] longLongValue] >= SAPMinimumMusicDurationSeconds;
    NSNumber *mode = state[@"offline_key_request_mode"];
    BOOL knownMode = mode && (mode.integerValue == 0 || mode.integerValue == 1);
    // The key-request call site is only checked on a Spotify build with a target profile.
    // Elsewhere the build patched it by code shape and nothing at runtime can confirm it.
    BOOL keyChecked = state[@"key_mode_checked"] ? [state[@"key_mode_checked"] boolValue] : YES;
    BOOL key = valid && (!keyChecked || knownMode);
    // Without the build-time guard Pixie re-applies the limits itself (launch retries, return to the app,
    // before each download); the confirmed quota below is what downloads need.
    BOOL guard = valid && [state[@"restriction_guard_active"] boolValue];
    NSMutableArray *blockers = [NSMutableArray array], *messages = [NSMutableArray array];
    if (!valid) {
        [blockers addObject:@"native_state_unverified"];
        [messages addObject:@"The native manager identity or state could not be verified."];
    } else {
        if (!key) {
            [blockers addObject:@"key_mode_unverified"];
            [messages addObject:@"The request-mode instruction could not be verified."];
        }
        if (!quota) {
            [blockers addObject:@"local_quota_unverified"];
            [messages addObject:@"The requested local track quota was not confirmed after preparation."];
        }
    }
    BOOL ready = valid && quota && key;
    return @{@"quota_ready":@(quota), @"local_patches_verified":@(guard && key && keyChecked), @"restriction_guard_active":@(guard),
        @"local_prepared":@(ready), @"authorization_checked":@NO,
        @"setup_blockers":[blockers copy],
        @"reason":ready ? @"Local settings prepared; device registration and per-track download authorization are separate checks." : [messages componentsJoinedByString:@"\n"]};
}
