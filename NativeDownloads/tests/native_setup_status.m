#import "NativeSetupStatus.h"
#include <assert.h>
int main(void) {@autoreleasepool {
    NSMutableDictionary *state=[@{@"music_limit":@(SAPMinimumTrackLimit),@"music_duration_seconds":@(SAPMinimumMusicDurationSeconds),
        @"restriction_guard_active":@YES,@"key_mode_checked":@YES,@"offline_key_request_mode":@0} mutableCopy];
    NSDictionary *full=SAPAssessNativeSetup(state,YES);
    assert([full[@"local_prepared"]boolValue] && [full[@"local_patches_verified"]boolValue]);
    assert(![full[@"authorization_checked"]boolValue]);
    // No build-time guard (EeveeSpotify injected without the Pixie build): Pixie re-applies the limits itself,
    // so a confirmed quota is enough; the missing guard is reported, not a blocker.
    state[@"restriction_guard_active"]=@NO;
    NSDictionary *unguarded=SAPAssessNativeSetup(state,YES);
    assert([unguarded[@"local_prepared"]boolValue] && ![unguarded[@"local_patches_verified"]boolValue]);
    assert(![unguarded[@"restriction_guard_active"]boolValue]);
    assert(![unguarded[@"setup_blockers"]containsObject:@"restriction_patch_unverified"]);
    state[@"restriction_guard_active"]=@YES;
    // Profiled build: modes 0 and 1 are known instructions, anything else blocks.
    state[@"offline_key_request_mode"]=@1;
    assert([SAPAssessNativeSetup(state,YES)[@"local_prepared"]boolValue]);
    [state removeObjectForKey:@"offline_key_request_mode"];
    assert([SAPAssessNativeSetup(state,YES)[@"setup_blockers"]containsObject:@"key_mode_unverified"]);
    state[@"offline_key_request_mode"]=@(-1);
    assert([SAPAssessNativeSetup(state,YES)[@"setup_blockers"]containsObject:@"key_mode_unverified"]);
    // No target profile: the call site cannot be read at runtime, so it does not block.
    [state removeObjectForKey:@"offline_key_request_mode"];state[@"key_mode_checked"]=@NO;
    NSDictionary *generic=SAPAssessNativeSetup(state,YES);
    assert([generic[@"local_prepared"]boolValue] && ![generic[@"local_patches_verified"]boolValue]);
    // The quota itself still blocks, as does an unreadable manager.
    state[@"music_limit"]=@0;
    assert([SAPAssessNativeSetup(state,YES)[@"setup_blockers"]isEqual:@[@"local_quota_unverified"]]);
    state[@"music_limit"]=@(SAPMinimumTrackLimit);state[@"music_duration_seconds"]=@0;
    assert([SAPAssessNativeSetup(state,YES)[@"setup_blockers"]isEqual:@[@"local_quota_unverified"]]);
    assert([SAPAssessNativeSetup(state,NO)[@"setup_blockers"]isEqual:@[@"native_state_unverified"]]);
    assert(![SAPAssessNativeSetup(state,NO)[@"local_prepared"]boolValue]);
    puts("PASS: confirmed quota required; guard reported not required; key mode checked only with a profile");
}return 0;}
