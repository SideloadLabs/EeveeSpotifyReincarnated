#import "Localization.h"
#import "OfflineDevices.h"
#import "DownloadCompatibility.h"
#import "TrackDownload.h"
#import "TrackJournal.h"
#import "WireProto.h"
#import "Deadline.h"
#import "DiagnosticTrace.h"
#import <dlfcn.h>
#import <objc/message.h>
#import <objc/runtime.h>

// Reads come from Spotify's in-process Offline API only (GetDevices, GetLocalDevice, LicenseStatus via
// SAPRefreshDownloadCompatibility): the core fetches them from the server itself, with its own session,
// on any Spotify version that has the Offline service. Releasing another device's slot has no native
// command, so that one POST (/offline/v1/devices/<id>/cache/<id>/disable) still uses Spotify's observed
// request headers; its result is confirmed by a fresh native read. Nothing is rewritten locally.
static NSDictionary *lastPlan;
static BOOL slotOperationActive;
static NSDictionary *deviceSnapshot(NSDictionary *native,NSString *error);
#ifdef SAP_TESTING
static Class testProtocol;
static void (^testHeaders)(void (^)(NSDictionary *));
void SAPOfflineDevicesTestEnvironment(Class protocolClass,void (^provider)(void (^)(NSDictionary *))) {
    testProtocol=protocolClass;testHeaders=[provider copy];
}
#endif
@interface SAPSlotRequest : NSObject <NSURLSessionTaskDelegate>
@property(nonatomic,strong) NSURLSession *session;
@property(nonatomic,strong) NSDictionary *headers,*native;
@property(nonatomic,strong) dispatch_source_t deadline;
@property(nonatomic,copy) void (^completion)(NSDictionary *,NSString *);
@property(nonatomic) BOOL finished;
@property(nonatomic,strong) NSMutableArray *released;
@property(nonatomic,strong) NSArray *selected;
@property(nonatomic) NSUInteger index;
@property(nonatomic) SAPTraceID traceOperation;
- (void)finish:(NSDictionary *)result error:(NSString *)error;
- (void)request:(NSString *)path method:(NSString *)method completion:(void (^)(NSData *,NSInteger,NSString *))reply;
@end
static NSMutableSet<SAPSlotRequest *> *slotRequests;
@implementation SAPSlotRequest
- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task willPerformHTTPRedirection:(NSHTTPURLResponse *)response newRequest:(NSURLRequest *)request completionHandler:(void (^)(NSURLRequest *))completionHandler {
    // These fixed account-management routes must not forward credentials or a
    // POST to an unreviewed redirect, even on another Spotify hostname.
    completionHandler(nil);
}
- (void)finish:(NSDictionary *)result error:(NSString *)error {
    if(self.finished)return;self.finished=YES;
    if(self.deadline){dispatch_source_cancel(self.deadline);self.deadline=nil;}
    [self.session invalidateAndCancel];self.session=nil;self.headers=nil;
    slotOperationActive=NO;
    SAP_TRACE("offline_devices","operation_finished",self.traceOperation,@{@"error":error?:@"",@"result":result?:@{},@"released_cache_ids":self.released?:@[]});
    SAP_JOURNAL_ACTION(@"offline_slot_operation_finished",@{@"error":error?:@"",@"result":result?:@{},@"released_cache_ids":self.released?:@[]});
    if(self.native&&(!result||(!self.selected&&[result[@"status"]isEqual:@"unconfirmed"])))result=deviceSnapshot(self.native,error);
    void (^done)(NSDictionary *,NSString *)=self.completion;self.completion=nil;
    [slotRequests removeObject:self];if(done)done(result,error);
}
- (void)request:(NSString *)path method:(NSString *)method completion:(void (^)(NSData *,NSInteger,NSString *))reply {
    if(self.finished)return;
    NSURL *url=[NSURL URLWithString:[@"https://spclient.wg.spotify.com/"stringByAppendingString:path]];
    if(![url.host isEqual:@"spclient.wg.spotify.com"] || ![url.scheme isEqual:@"https"]){reply(nil,0,@"Invalid management URL");return;}
    NSMutableURLRequest *request=[NSMutableURLRequest requestWithURL:url cachePolicy:NSURLRequestReloadIgnoringLocalCacheData timeoutInterval:12];
    request.HTTPMethod=method;
    [self.headers enumerateKeysAndObjectsUsingBlock:^(id key,id value,BOOL *stop){
        if([key isKindOfClass:NSString.class]&&[value isKindOfClass:NSString.class])[request setValue:value forHTTPHeaderField:key];
    }];
    [request setValue:@"application/x-protobuf" forHTTPHeaderField:@"Accept"];
    [request setValue:@"no-cache" forHTTPHeaderField:@"Cache-Control"];
    if([method isEqual:@"POST"]){request.HTTPBody=NSData.data;[request setValue:@"application/x-protobuf" forHTTPHeaderField:@"Content-Type"];}
    SAP_JOURNAL_ACTION(@"offline_slot_http_sent",@{@"method":method,@"path":path});
    __block SAPTraceID trace=0;
    SAPTraceWithOperation(self.traceOperation,^{if(SAPTraceIsActive())trace=SAPTraceBegin(@"management_https_request",@"pixie",@{@"method":method,@"host":@"spclient.wg.spotify.com",@"path":path,@"mutating":@([method isEqual:@"POST"]),@"automatic_replay":@NO});});
    __weak SAPSlotRequest *weakSelf=self;
    [[self.session dataTaskWithRequest:request completionHandler:^(NSData *data,NSURLResponse *response,NSError *error){
        dispatch_async(dispatch_get_main_queue(),^{
            SAPSlotRequest *self=weakSelf;if(!self||self.finished)return;
            NSInteger status=[response isKindOfClass:NSHTTPURLResponse.class]?[(NSHTTPURLResponse *)response statusCode]:0;
            SAP_JOURNAL_ACTION(@"offline_slot_http_reply",@{@"method":method,@"path":path,@"http_status":@(status),@"bytes":@(data.length),@"error_domain":error.domain?:@"",@"error_code":@(error.code)});
            SAP_TRACE("http","management_completion",trace,@{@"http_status":@(status),@"bytes":@(data.length),@"error_domain":error.domain?:@"",@"error_code":@(error.code),@"authenticated_headers_logged":@NO});
            if(error || status<200 || status>=300 || data.length>8*1024*1024) {
                reply(nil,status,[NSString stringWithFormat:SAPLocalized(@"spotify_management_request_returned_http_no"),method,(long)status,error.localizedDescription?:@"no transport error"]);return;
            }
            reply(data?:NSData.data,status,nil);
        });
    }]resume];
}
@end

static SAPSlotRequest *beginSlots(void (^completion)(NSDictionary *,NSString *)) {
    if(slotOperationActive){if(completion)completion(nil,SAPLocalized(@"another_offline_device_operation_is_in"));return nil;}
    slotOperationActive=YES;
    SAPSlotRequest *op=[SAPSlotRequest new];op.completion=completion;op.released=[NSMutableArray array];
    op.traceOperation=SAPTraceCurrentOperation();if(!op.traceOperation&&SAPTraceIsActive())op.traceOperation=SAPTraceBegin(@"offline_device_management",@"pixie_ui",@{});
    if(!slotRequests)slotRequests=[NSMutableSet set];[slotRequests addObject:op];
    NSURLSessionConfiguration *configuration=NSURLSessionConfiguration.ephemeralSessionConfiguration;
    configuration.URLCache=nil;configuration.HTTPCookieStorage=nil;configuration.HTTPShouldSetCookies=NO;
#ifdef SAP_TESTING
    if(testProtocol)configuration.protocolClasses=@[testProtocol];
#endif
    op.session=[NSURLSession sessionWithConfiguration:configuration delegate:op delegateQueue:nil];
    __weak SAPSlotRequest *weakOp=op;
    op.deadline=SAPScheduleDeadline(dispatch_get_main_queue(),60,^{
        SAPSlotRequest *op=weakOp;if(op)[op finish:@{@"released_cache_ids":op.released?:@[],@"status":@"unconfirmed"} error:SAPLocalized(@"offline_device_operation_timed_out_no")];
    });
    return op;
}
static void withHeaders(SAPSlotRequest *op,void (^ready)(SAPSlotRequest *)) {
    SAP_TRACE("offline_devices","waiting_for_existing_authentication",op.traceOperation,@{@"credentials_logged":@NO});
    __weak SAPSlotRequest *weakOp=op;
    void (^received)(NSDictionary *)=^(NSDictionary *headers){
        dispatch_async(dispatch_get_main_queue(),^{
            SAPSlotRequest *op=weakOp;if(!op||op.finished||op.headers)return;
            if(![headers isKindOfClass:NSDictionary.class]){[op finish:nil error:SAPLocalized(@"the_authenticated_request_provider_returned_invalid")];return;}
            NSMutableDictionary *allowed=[NSMutableDictionary dictionary];
            NSSet *names=[NSSet setWithArray:@[@"authorization",@"client-token",@"spotify-app-version",@"app-platform",@"user-agent",
                @"x-client-id",@"accept-language",@"time-zone"]];
            for(id key in headers)if([key isKindOfClass:NSString.class]&&[names containsObject:[key lowercaseString]]&&[headers[key]isKindOfClass:NSString.class])allowed[key]=headers[key];
            BOOL authenticated=NO;
            for(NSString *key in allowed)if([key caseInsensitiveCompare:@"Authorization"]==NSOrderedSame&&[allowed[key]hasPrefix:@"Bearer "])authenticated=YES;
            if(!authenticated){[op finish:nil error:SAPLocalized(@"spotify_s_existing_authenticated_headers_are")];return;}
            SAP_TRACE("offline_devices","existing_authentication_available",op.traceOperation,@{@"credentials_logged":@NO});
            op.headers=allowed;ready(op);
        });
    };
#ifdef SAP_TESTING
    if(testHeaders){testHeaders(received);return;}
#endif
    // EeveeSpotify exposes the headers it already observes as a class method
    // (EeveeSpotify.PixieAuthentication).
    Class eevee=NSClassFromString(@"PixieAuthentication");
    SEL selector=NSSelectorFromString(@"headersWithCompletion:");
    Method method=eevee?class_getClassMethod(eevee,selector):NULL;
    char resultType[8]={0},callbackType[8]={0};
    BOOL valid=method && method_getNumberOfArguments(method)==3;
    if(valid) {
        method_getReturnType(method,resultType,sizeof(resultType));
        method_getArgumentType(method,2,callbackType,sizeof(callbackType));
        valid=resultType[0]=='v' && callbackType[0]=='@' && callbackType[1]=='?';
    }
    SAP_TRACE("offline_devices","authentication_provider_resolved",op.traceOperation,
        @{@"provider":valid?@"Eevee.PixieAuthentication":@"none",@"class_present":@(eevee!=Nil),@"signature_valid":@(valid),@"credentials_logged":@NO});
    if(!valid){[op finish:nil error:SAPLocalized(@"the_authenticated_request_provider_eeveespotify_is")];return;}
    ((void (*)(id,SEL,void (^)(NSDictionary *)))objc_msgSend)(eevee,selector,received);
}
static NSArray *activeDevices(NSArray *devices) {
    NSMutableArray *result=[NSMutableArray array];
    for(NSDictionary *device in devices)if([device[@"offline_enabled"]boolValue])[result addObject:device];
    return result;
}
static BOOL validIdentity(NSDictionary *device) {
    for(NSString *name in @[@"device_id",@"cache_id"]) {
        id value=device[name];if(![value isKindOfClass:NSString.class]||![value length]||[value length]>512)return NO;
    }
    return YES;
}
static NSString *deviceKey(NSDictionary *device) {
    if(!validIdentity(device))return nil;
    return [NSString stringWithFormat:@"%lu:%@%@",(unsigned long)[device[@"device_id"]length],device[@"device_id"],device[@"cache_id"]];
}
static NSSet *deviceKeys(NSArray *devices) {
    NSMutableSet *keys=[NSMutableSet set];
    for(NSDictionary *device in devices){NSString *key=deviceKey(device);if(!key||[keys containsObject:key])return nil;[keys addObject:key];}
    return keys;
}
// Device records the native list reports, each exact (device_id, cache_id) pair once.
static NSArray *nativeDevices(NSDictionary *native) {
    NSMutableArray *result=[NSMutableArray array];NSMutableSet *keys=[NSMutableSet set];
    id list=native[@"sources"][@"devices"][@"devices"];
    if(![list isKindOfClass:NSArray.class])return result;
    for(NSDictionary *device in list) {
        NSString *key=[device isKindOfClass:NSDictionary.class]?deviceKey(device):nil;
        if(!key||[keys containsObject:key])continue;
        [keys addObject:key];[result addObject:device];
    }
    return result;
}
static NSDictionary *nativeQuota(NSDictionary *native) {
    NSDictionary *licenses=native[@"sources"][@"licenses"];
    if(![licenses[@"read_status"]isEqual:@"received"]||[licenses[@"error"]longLongValue])return nil;
    NSInteger maximum=[licenses[@"max_licenses"]integerValue],free=[licenses[@"free_licenses"]integerValue];
    if(maximum<=0||maximum>1000||free<0||free>maximum)return nil;
    return @{@"max_licenses":@(maximum),@"free_licenses":@(free)};
}
// Only the sources device management needs. Unrelated checks (storage preflight, the local track quota)
// may be missing on some Spotify builds and must not hide the device list.
static NSString *nativeProblem(NSDictionary *native) {
    if(![native isKindOfClass:NSDictionary.class]||!native[@"finished_at"])return SAPLocalized(@"registration_state_is_unavailable_play_one");
    double age=NSDate.date.timeIntervalSince1970-[native[@"finished_at"]doubleValue];
    if(age<0||age>90)return SAPLocalized(@"this_snapshot_is_stale_refresh_before");
    NSDictionary *s=native[@"sources"];
    if(![s[@"local_device"][@"read_status"]isEqual:@"received"]||!validIdentity(s[@"local_device"][@"device"]))
        return SAPLocalized(@"the_current_device_identity_is_unavailable");
    if(![s[@"devices"][@"read_status"]isEqual:@"received"]||[s[@"devices"][@"error"]longLongValue]||!nativeQuota(native))
        return SAPLocalized(@"native_and_direct_source_states_do");
    return nil;
}
static NSDictionary *deviceSnapshot(NSDictionary *native,NSString *error) {
    NSString *problem=nativeProblem(native);
    BOOL allowed=!error&&!problem;
    NSDictionary *local=native[@"sources"][@"local_device"][@"device"];
    BOOL localValid=[native[@"sources"][@"local_device"][@"read_status"]isEqual:@"received"]&&validIdentity(local);
    NSMutableArray *records=[NSMutableArray array];
    for(NSDictionary *device in nativeDevices(native)) {
        NSMutableDictionary *copy=[device mutableCopy];
        copy[@"is_current_device"]=@(localValid&&[deviceKey(device)isEqual:deviceKey(local)]);
        if(allowed)copy[@"selection_token"]=NSUUID.UUID.UUIDString;
        [records addObject:copy];
    }
    BOOL currentListed=NO;for(NSDictionary *device in records)if([device[@"is_current_device"]boolValue])currentListed=YES;
    if(localValid&&!currentListed) {
        NSMutableDictionary *current=[local mutableCopy];current[@"is_current_device"]=@YES;
        current[@"registration_status"]=allowed?@"not_registered":@"local_snapshot_only";
        current[@"synthetic_record"]=@YES;[records addObject:current];
    }
    NSString *nativeStatus=native?native[@"sources"][@"devices"][@"read_status"]?:@"unavailable":@"unavailable";
    double nativeAge=NSDate.date.timeIntervalSince1970-[native[@"finished_at"]doubleValue];
    if(native[@"finished_at"]&&(nativeAge<0||nativeAge>90))nativeStatus=@"stale";
    for(NSString *name in @[@"local_device",@"devices",@"licenses"]) {
        NSString *status=native[@"sources"][name][@"read_status"];
        if(status&&![status isEqual:@"received"]){nativeStatus=status;break;}
    }
    NSMutableDictionary *snapshot=[@{@"id":NSUUID.UUID.UUIDString,@"created_at":@(NSDate.date.timeIntervalSince1970),
        @"devices":records,@"active_devices":activeDevices(records),@"local_device":localValid?local:@{},
        @"native_snapshot":native?:@{},
        // The core reads the registry from the server itself; the "direct" row shows that read.
        @"native_read_status":nativeStatus,@"direct_read_status":native[@"sources"][@"devices"][@"read_status"]?:@"unavailable",
        @"actions_allowed":@(allowed),@"source":@"native_offline_api"}mutableCopy];
    NSDictionary *quota=nativeQuota(native);
    if(quota){[snapshot addEntriesFromDictionary:quota];snapshot[@"quota_source"]=@"native";}
    NSString *reason=error?:problem;
    if(reason)snapshot[@"detail"]=reason;
    return snapshot;
}
// The registration state the user reviewed is still the current one.
static BOOL nativeMatchesPlan(NSDictionary *native,NSDictionary *plan) {
    if(nativeProblem(native))return NO;
    NSDictionary *quota=nativeQuota(native);
    return [deviceKey(native[@"sources"][@"local_device"][@"device"])isEqual:deviceKey(plan[@"local_device"])]&&
        [deviceKeys(activeDevices(nativeDevices(native)))isEqual:deviceKeys(plan[@"active_devices"])]&&
        [quota[@"free_licenses"]isEqual:plan[@"free_licenses"]]&&[quota[@"max_licenses"]isEqual:plan[@"max_licenses"]];
}
void SAPPreviewOfflineDeviceSlots(void (^completion)(NSDictionary *,NSString *)) {
    if(!NSThread.isMainThread){dispatch_async(dispatch_get_main_queue(),^{SAPPreviewOfflineDeviceSlots(completion);});return;}
    if(slotOperationActive){if(completion)completion(nil,SAPLocalized(@"another_offline_device_operation_is_in"));return;}
    lastPlan=nil;
    SAPRefreshDownloadCompatibility(^(NSDictionary *native){
        NSDictionary *snapshot=deviceSnapshot(native,nil);
        lastPlan=[snapshot[@"actions_allowed"]boolValue]?snapshot:nil;
        SAP_JOURNAL_ACTION(@"offline_slot_registry_read",@{@"source":@"native_offline_api",@"actions_allowed":snapshot[@"actions_allowed"],
            @"active_devices":@([snapshot[@"active_devices"]count]),@"free_licenses":snapshot[@"free_licenses"]?:NSNull.null,@"max_licenses":snapshot[@"max_licenses"]?:NSNull.null,
            @"native_read_status":snapshot[@"native_read_status"]?:@"",@"detail":snapshot[@"detail"]?:@""});
        if(completion)completion(snapshot,snapshot[@"detail"]);
    });
}
static NSString *pathComponent(NSString *value) {
    return [value stringByAddingPercentEncodingWithAllowedCharacters:[NSCharacterSet characterSetWithCharactersInString:@"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"]];
}
static void releaseNext(SAPSlotRequest *op,NSDictionary *before) {
    if(op.finished)return;
    if(op.index>=op.selected.count) {
        [op finish:@{@"status":@"verified",@"released_cache_ids":[op.released copy],@"free_licenses":before[@"free_licenses"],@"max_licenses":before[@"max_licenses"]} error:nil];return;
    }
    NSDictionary *device=op.selected[op.index];
    NSString *path=[NSString stringWithFormat:@"offline/v1/devices/%@/cache/%@/disable",pathComponent(device[@"device_id"]),pathComponent(device[@"cache_id"])];
    [op request:path method:@"POST" completion:^(NSData *data,NSInteger status,NSString *error){
        if(error){[op finish:@{@"status":@"unconfirmed",@"released_cache_ids":[op.released copy]} error:error];return;}
        SAPRefreshDownloadCompatibility(^(NSDictionary *native){
            if(op.finished)return;op.native=native;
            NSString *problem=nativeProblem(native);
            if(problem){[op finish:@{@"status":@"unconfirmed",@"released_cache_ids":[op.released copy]} error:problem];return;}
            NSDictionary *after=nativeQuota(native);
            BOOL stillEnabled=[deviceKeys(activeDevices(nativeDevices(native)))containsObject:deviceKey(device)];
            if(stillEnabled || ![after[@"max_licenses"]isEqual:before[@"max_licenses"]] || [after[@"free_licenses"]integerValue]<[before[@"free_licenses"]integerValue]+1) {
                [op finish:@{@"status":@"unconfirmed",@"released_cache_ids":[op.released copy],@"observed_quota":after?:@{}} error:SAPLocalized(@"spotify_acknowledged_the_command_but_a")];return;
            }
            [op.released addObject:device[@"cache_id"]];op.index++;
            releaseNext(op,after);
        });
    }];
}
static void releaseSelection(NSString *planID,NSArray<NSString *> *cacheIDs,BOOL tokens,void (^completion)(NSDictionary *,NSString *)) {
    if(!NSThread.isMainThread){dispatch_async(dispatch_get_main_queue(),^{releaseSelection(planID,cacheIDs,tokens,completion);});return;}
    NSDictionary *plan=lastPlan;lastPlan=nil;
    if(![plan[@"id"]isEqual:planID] || !cacheIDs.count || [NSSet setWithArray:cacheIDs].count!=cacheIDs.count ||
       NSDate.date.timeIntervalSince1970-[plan[@"created_at"]doubleValue]>90 || NSDate.date.timeIntervalSince1970<[plan[@"created_at"]doubleValue]) {
        if(completion)completion(nil,SAPLocalized(@"the_reviewed_device_selection_is_missing"));return;
    }
    NSMutableArray *selected=[NSMutableArray array];
    for(NSDictionary *device in plan[@"active_devices"])if(![device[@"synthetic_record"]boolValue]&&[cacheIDs containsObject:device[tokens?@"selection_token":@"cache_id"]])[selected addObject:device];
    if(selected.count!=cacheIDs.count){if(completion)completion(nil,SAPLocalized(@"the_selected_registrations_were_not_in"));return;}
    SAPSlotRequest *op=beginSlots(completion);if(!op)return;op.selected=selected;
    SAP_JOURNAL_ACTION(@"offline_slot_release_confirmed",@{@"plan_id":planID,@"selected_cache_ids":cacheIDs});
    // Read afresh and compare with the reviewed snapshot before any POST.
    SAPRefreshDownloadCompatibility(^(NSDictionary *native){
        if(op.finished)return;op.native=native;
        if(!nativeMatchesPlan(native,plan)){[op finish:nil error:SAPLocalized(@"the_registration_state_changed_after_review")];return;}
        NSDictionary *before=nativeQuota(native);
        withHeaders(op,^(SAPSlotRequest *request){releaseNext(request,before);});
    });
}
void SAPReleaseOfflineDeviceSlots(NSString *planID,NSArray<NSString *> *cacheIDs,void (^completion)(NSDictionary *,NSString *)) {
    releaseSelection(planID,cacheIDs,NO,completion);
}
void SAPDisableOfflineDevice(NSString *planID,NSString *selectionToken,void (^completion)(NSDictionary *,NSString *)) {
    releaseSelection(planID,selectionToken?@[selectionToken]:@[],YES,completion);
}
void SAPEnableOfflineOnCurrentDevice(void (^completion)(NSDictionary *,NSString *)) {
    if(!NSThread.isMainThread){dispatch_async(dispatch_get_main_queue(),^{SAPEnableOfflineOnCurrentDevice(completion);});return;}
    // A fresh native read is also required when enabling.
    SAPPreviewOfflineDeviceSlots(^(NSDictionary *plan,NSString *error){
        if(error||![plan[@"actions_allowed"]boolValue]){if(completion)completion(plan,error?:SAPLocalized(@"registration_state_is_unavailable_play_one"));return;}
        NSDictionary *before=plan[@"native_snapshot"],*local=plan[@"local_device"];
        if([local[@"offline_enabled"]boolValue]&&[before[@"sources"][@"playback"][@"allowed"]boolValue]) {
            if(completion)completion(before,nil);return;
        }
        if([plan[@"free_licenses"]integerValue]<=0){if(completion)completion(before,SAPLocalized(@"no_free_offline_device_slot_was"));return;}
        lastPlan=nil;SAPSlotRequest *op=beginSlots(completion);if(!op)return;
        SAPCallOfflineCommandOnce(@"SetOfflinePlaybackAllowed",SAPProtoInteger(1,1),^(NSData *data,NSString *commandError){
            if(op.finished)return;
            NSArray *fields=data?SAPProtoFields(data):nil;
            if(commandError||!fields||SAPProtoNumber(fields,1,0)!=1) {
                [op finish:nil error:commandError?:SAPLocalized(@"spotify_did_not_confirm_the_enable")];return;
            }
            SAPRefreshDownloadCompatibility(^(NSDictionary *after){
                if(op.finished)return;op.native=after;
                NSDictionary *observed=after[@"sources"][@"local_device"][@"device"];
                BOOL registered=!nativeProblem(after)&&
                    [deviceKey(local)isEqual:deviceKey(observed)]&&[observed[@"offline_enabled"]boolValue]&&
                    [after[@"sources"][@"playback"][@"read_status"]isEqual:@"received"]&&[after[@"sources"][@"playback"][@"allowed"]boolValue];
                SAP_JOURNAL_ACTION(@"offline_current_device_enable_result",@{@"registration_observed":@(registered),@"check":after,@"audio_playback_tested":@NO});
                [op finish:after error:registered?nil:SAPLocalized(@"spotify_acknowledged_the_command_but_this")];
            });
        });
    });
}
