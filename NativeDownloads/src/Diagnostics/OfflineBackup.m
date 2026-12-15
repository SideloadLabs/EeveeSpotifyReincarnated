#import "OfflineBackup.h"
#import "WireProto.h"
#import "TrackDownload.h"
#import "TrackJournal.h"
#import "Diagnostics.h"
#import <objc/runtime.h>

NSString *const SAPOfflineBackupService=@"spotify.offline_playable_cache_esperanto.proto.OfflinePlayableCache";
NSString *const SAPOfflineAccessDidChangeNotification=@"SAPOfflineAccessDidChangeNotification";
// The last state seen, saved as state + 1 so that a missing value reads as unknown.
static NSString *const savedAccessKey=@"PixieOfflineAccess";
// Spotify's Offline access switch (Settings → Offline): Offline Backup stays empty while it is off.
static NSString *const offlineService=@"spotify.offline_esperanto.proto.Offline";

static NSData *message(NSArray<NSData *> *parts) {
    NSMutableData *data=[NSMutableData data];for(NSData *part in parts)[data appendData:part];return data;
}
NSData *SAPOfflineBackupTracksRequest(NSUInteger length) {
    NSData *query=message(@[SAPProtoInteger(2,14),SAPProtoBytes(3,SAPProtoInteger(2,length))]);
    NSData *track=message(@[SAPProtoInteger(2,1),SAPProtoInteger(3,1),SAPProtoInteger(4,1)]);
    NSData *policy=message(@[SAPProtoBytes(1,track),SAPProtoInteger(3,1),SAPProtoBytes(14,SAPProtoInteger(2,1))]);
    return message(@[SAPProtoBytes(1,query),SAPProtoBytes(2,policy)]);
}
// GetTracksResponse { status { code = 1 }, data { item = 1 (repeated), unfiltered_length = 2 } }. Spotify answers
// with HTTP-style codes: 200 (or no code) is success.
NSInteger SAPOfflineBackupTrackCount(NSData *reply) {
    NSArray *fields=reply?SAPProtoFields(reply):nil;
    if(!fields)return -1;
    int32_t code=(int32_t)SAPProtoNumber(SAPProtoFields(SAPProtoData(fields,1)),1,0);
    if(code!=0&&(code<200||code>=300))return -1;
    NSArray *data=SAPProtoFields(SAPProtoData(fields,2));
    NSInteger items=0;BOOL total=NO;
    for(NSDictionary *field in data){unsigned number=[field[@"number"]unsignedIntValue];if(number==1)items++;else if(number==2)total=YES;}
    return total?(NSInteger)SAPProtoNumber(data,2,0):items;
}
static NSInteger lastCount=-1,lastAccess=-1;
NSInteger SAPOfflineBackupLastCount(void) {return lastCount;}
void SAPOfflineBackupRefreshCount(void (^completion)(NSInteger)) {
    SAPCallReadOnlyService(SAPOfflineBackupService,@"GetTracks",SAPOfflineBackupTracksRequest(1),^(NSData *reply,NSString *error){
        NSInteger count=error?-1:SAPOfflineBackupTrackCount(reply);
        if(count>=0)lastCount=count;
        if(completion)completion(count);
    });
}

NSInteger SAPOfflineAccessState(NSData *status) {
    NSArray *fields=status?SAPProtoFields(status):nil;
    return fields?(SAPProtoNumber(fields,2,0)!=0):-1;
}
NSInteger SAPOfflineAccessLastState(void) {return lastAccess;}
static void noteAccess(NSInteger state) {
    if(state<0||state==lastAccess)return;
    lastAccess=state;[NSUserDefaults.standardUserDefaults setInteger:state+1 forKey:savedAccessKey];
    [NSNotificationCenter.defaultCenter postNotificationName:SAPOfflineAccessDidChangeNotification object:nil];
}
// With Pixie, Offline access is on by default: on an install where it was never applied, the first answer Spotify
// gives turns it on. It counts as applied once Spotify reports it on (or accepts turning it on); a refusal leaves it
// for the next launch, one attempt per launch. After that the switch is the user's, here and in Spotify's settings.
static NSString *const defaultAppliedKey=@"PixieOfflineAccessDefaultApplied";
static void applyDefault(NSInteger state) {
    static BOOL attempted;
    NSUserDefaults *defaults=NSUserDefaults.standardUserDefaults;
    if(state<0||attempted||[defaults boolForKey:defaultAppliedKey])return;
    attempted=YES;
    if(state==1){[defaults setBool:YES forKey:defaultAppliedKey];return;}
    SAPOfflineAccessSet(YES,^(BOOL accepted,__unused NSString *error){if(accepted)[NSUserDefaults.standardUserDefaults setBool:YES forKey:defaultAppliedKey];});
}
// Spotify 9.2.4 and later show Offline Backup in Your Library only while the core's playable cache says it was added
// there (9.2.2 builds the row in the app and has no such command). Spotify moved that state into the core once, from
// an old app setting that was never set with Pixie, so the row is missing. While Offline access is on, Pixie adds it
// once per Spotify version, as the "+" on the backup page did: it counts as done once the core accepts; a refusal
// waits for the next launch, one attempt per launch. Within a version the row is the user's: removing it is not
// undone. Moving to another version (either way) adds it again once, since the core state may not survive the move.
static NSString *const libraryAddedKey=@"PixieOfflineBackupAddedToLibrary";
// SetAddedToYourLibraryResponse { status { code = 1 } }: as with GetTracks, 200 (or no code) is success.
BOOL SAPOfflineBackupLibraryAccepted(NSData *reply) {
    NSArray *fields=reply?SAPProtoFields(reply):nil;
    if(!fields)return NO;
    int32_t code=(int32_t)SAPProtoNumber(SAPProtoFields(SAPProtoData(fields,1)),1,0);
    return code==0||(code>=200&&code<300);
}
BOOL SAPOfflineBackupLibraryInCore(NSString *version) {
    return [version isKindOfClass:NSString.class]&&version.length&&[version compare:@"9.2.4" options:NSNumericSearch]!=NSOrderedAscending;
}
static void addToLibrary(NSInteger state) {
    static BOOL attempted;
    NSUserDefaults *defaults=NSUserDefaults.standardUserDefaults;
    NSString *version=NSBundle.mainBundle.infoDictionary[@"CFBundleShortVersionString"];
    if(!SAPOfflineBackupLibraryInCore(version)){[defaults removeObjectForKey:libraryAddedKey];return;}
    if(state!=1||attempted||[[defaults stringForKey:libraryAddedKey]isEqual:version])return;
    attempted=YES;
    SAPAddOfflineBackupToLibraryOnce(^(NSData *reply,NSString *error){
        BOOL accepted=!error&&SAPOfflineBackupLibraryAccepted(reply);
        if(accepted)[NSUserDefaults.standardUserDefaults setObject:version forKey:libraryAddedKey];
        SAP_JOURNAL_ACTION(@"offline_backup_library_added",@{@"accepted":@(accepted),@"spotify_version":version,@"error":error?:@""});
    });
}
// Spotify's own settings follow the same stream: it answers at once and again whenever the switch changes, from
// either place. A stream that ends or fails is opened again after a pause.
void SAPOfflineAccessObserve(void) {
    static dispatch_block_t cancel;
    if(cancel)return;
    cancel=SAPSubscribeReadOnlyService(offlineService,@"SubscribeOfflinePlaybackStatus",NSData.data,^(NSData *status,NSString *error){
        if(status){NSInteger state=SAPOfflineAccessState(status);noteAccess(state);applyDefault(state);addToLibrary(state);return;}
        if(!error)return;
        cancel=nil;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(10*NSEC_PER_SEC)),dispatch_get_main_queue(),^{SAPOfflineAccessObserve();});
    });
}
// SetOfflinePlaybackAllowedRequest { allowed = 1 } → SetOfflinePlaybackAllowedResponse { success = 1 }.
void SAPOfflineAccessSet(BOOL enabled,void (^completion)(BOOL,NSString *)) {
    NSInteger previous=SAPOfflineAccessLastState();
    SAPCallOfflineCommandOnce(@"SetOfflinePlaybackAllowed",SAPProtoInteger(1,enabled?1:0),^(NSData *reply,NSString *error){
        BOOL accepted=SAPProtoNumber(SAPProtoFields(reply),1,0)!=0;
        if(accepted){noteAccess(enabled);
            SAP_JOURNAL_ACTION(@"offline_access_set",@{@"enabled":@(enabled),@"accepted":@YES,@"error":@""});
            if(completion)completion(YES,nil);return;
        }
        if(error){
            SAP_JOURNAL_ACTION(@"offline_access_set",@{@"enabled":@(enabled),@"accepted":@NO,@"error":error});
            if(completion)completion(NO,error);return;
        }
        // Some Spotify builds acknowledge the command with an empty response and
        // publish the result only through SubscribeOfflinePlaybackStatus. Wait
        // briefly for that authoritative state instead of treating the empty
        // acknowledgement as a refusal.
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(2*NSEC_PER_SEC)),dispatch_get_main_queue(),^{
            NSInteger expected=enabled?1:0;
            BOOL confirmed=SAPOfflineAccessLastState()==expected && previous!=expected;
            if(confirmed)noteAccess(enabled);
            SAP_JOURNAL_ACTION(@"offline_access_set",@{@"enabled":@(enabled),@"accepted":@(confirmed),@"error":@""});
            if(completion)completion(confirmed,confirmed?nil:error);
        });
    });
}

// Spotify's own answers keep the backup page closed on this account even while the core holds tracks (the page
// says it cannot open on this device). With Pixie the core's backup is on, so the entry points also open while
// Offline access is on. Spotify's own getter still runs first and its yes is kept.
static void openWhileOn(Class cls,NSString *name) {
    SEL sel=NSSelectorFromString(name);
    Method method=class_getInstanceMethod(cls,sel);
    if(!method)return;
    char type[8];method_getReturnType(method,type,sizeof(type));
    if(type[0]!='B'&&type[0]!='c')return;
    BOOL (*original)(id,SEL)=(void *)method_getImplementation(method);
    method_setImplementation(method,imp_implementationWithBlock(^BOOL(id self){return original(self,sel)||lastAccess==1;}));
}
BOOL SAPOfflineBackupHookEntry(void) {
    static BOOL provider,curation;
    Class availability=NSClassFromString(@"_TtC25Offline_PlayableCacheImpl47PlayableCacheAvailabilityProviderImplementation");
    Class handler=NSClassFromString(@"_TtC25Offline_PlayableCacheImpl42PlayableCacheCurationHandlerImplementation");
    if(!provider&&availability){openWhileOn(availability,@"isAvailable");openWhileOn(availability,@"isAvailableAndWithEnoughContent");provider=YES;}
    if(!curation&&handler){openWhileOn(handler,@"isCurated");curation=YES;}
    return provider&&curation;
}
void SAPInstallOfflineBackup(void) {
    static dispatch_once_t once;
    dispatch_once(&once,^{
        // Until the stream answers, the state from the last launch decides the entry points.
        NSInteger saved=[NSUserDefaults.standardUserDefaults integerForKey:savedAccessKey];
        if(saved>0)lastAccess=saved-1;
        dispatch_async(dispatch_get_main_queue(),^{SAPOfflineAccessObserve();});
        // The Swift classes register during launch: retry for half a minute.
        __block NSUInteger tries=0;__block void (^hook)(void);
        hook=^{if(!SAPOfflineBackupHookEntry()&&++tries<30)dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)NSEC_PER_SEC),dispatch_get_main_queue(),hook);};
        dispatch_async(dispatch_get_main_queue(),hook);
    });
}
