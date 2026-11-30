#import <Foundation/Foundation.h>
#import "OfflineBackup.h"
#import "WireProto.h"
#import "Diagnostics.h"
#import <objc/runtime.h>
#import <objc/message.h>
#include <assert.h>

static NSMutableArray<NSDictionary *> *actions,*calls,*commands;
static NSMutableDictionary<NSString *,NSArray *> *replies; // method -> @[data or NSNull, error or NSNull]
static NSData *commandReply;
static void (^stream)(NSData *,NSString *);
void SAPJournalNoteAction(NSString *name,NSDictionary *facts) {[actions addObject:@{@"name":name,@"facts":facts?:@{}}];}
void SAPCallReadOnlyService(NSString *service,NSString *method,NSData *payload,void (^reply)(NSData *,NSString *)) {
    [calls addObject:@{@"service":service,@"method":method,@"payload":payload}];
    NSArray *answer=replies[method];
    dispatch_async(dispatch_get_main_queue(),^{reply(answer[0]==NSNull.null?nil:answer[0],answer[1]==NSNull.null?nil:answer[1]);});
}
dispatch_block_t SAPSubscribeReadOnlyService(NSString *service,NSString *method,NSData *payload,void (^reply)(NSData *,NSString *)) {
    [calls addObject:@{@"service":service,@"method":method,@"payload":payload}];stream=[reply copy];return ^{};
}
void SAPCallOfflineCommandOnce(NSString *method,NSData *payload,void (^completion)(NSData *,NSString *)) {
    [commands addObject:@{@"method":method,@"payload":payload}];
    dispatch_async(dispatch_get_main_queue(),^{completion(commandReply,commandReply?nil:@"failed");});
}
// A stand-in for Spotify's availability provider and curation handler.
static BOOL fakeAnswer;
static BOOL fakeSpotifyAnswer(__unused id self,__unused SEL sel){return fakeAnswer;}

static NSData *join(NSArray<NSData *> *parts) {NSMutableData *d=[NSMutableData data];for(NSData *p in parts)[d appendData:p];return d;}
static NSData *tracksReply(int32_t code,NSUInteger rows,NSNumber *total) {
    NSMutableArray *data=[NSMutableArray array];
    for(NSUInteger i=0;i<rows;i++)[data addObject:SAPProtoBytes(1,SAPProtoInteger(1,i+1))];
    if(total)[data addObject:SAPProtoInteger(2,total.unsignedLongLongValue)];
    return join(@[SAPProtoBytes(1,code?SAPProtoInteger(1,(uint64_t)(int64_t)code):NSData.data),SAPProtoBytes(2,join(data))]);
}
static void waitFor(BOOL (^done)(void)) {
    for(int i=0;i<500&&!done();i++)[NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.01]];
    assert(done());
}
static void spin(void) {[NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.1]];}

int main(void) {@autoreleasepool{
    actions=[NSMutableArray array];calls=[NSMutableArray array];commands=[NSMutableArray array];replies=[NSMutableDictionary dictionary];
    NSUserDefaults *defaults=NSUserDefaults.standardUserDefaults;
    __block NSUInteger changes=0;
    id observer=[NSNotificationCenter.defaultCenter addObserverForName:SAPOfflineAccessDidChangeNotification object:nil queue:nil usingBlock:^(__unused NSNotification *n){changes++;}];

    // Offline access is the switch Spotify's settings show: explicitly_enabled (2), not allowed (1), which downloads
    // also turn on implicitly (3). Unknown is never read as off.
    const uint8_t junk[]={0xff,0xff,0xff};NSData *bad=[NSData dataWithBytes:junk length:3];
    assert(SAPOfflineAccessState(join(@[SAPProtoInteger(1,1),SAPProtoInteger(2,1)]))==1&&SAPOfflineAccessState(SAPProtoInteger(2,1))==1);
    assert(SAPOfflineAccessState(join(@[SAPProtoInteger(1,1),SAPProtoInteger(3,1)]))==0);   // on only because of downloads
    assert(SAPOfflineAccessState(NSData.data)==0&&SAPOfflineAccessState(nil)==-1&&SAPOfflineAccessState(bad)==-1);

    // At launch the last launch's state applies until Spotify's own status stream answers; the stream is the only call.
    [defaults setInteger:2 forKey:@"PixieOfflineAccess"];[defaults removeObjectForKey:@"PixieOfflineAccessDefaultApplied"];
    assert(SAPOfflineAccessLastState()==-1);
    SAPInstallOfflineBackup();spin();
    assert(SAPOfflineAccessLastState()==1&&commands.count==0&&calls.count==1&&changes==0);
    assert([calls[0][@"service"]isEqual:@"spotify.offline_esperanto.proto.Offline"]&&[calls[0][@"method"]isEqual:@"SubscribeOfflinePlaybackStatus"]&&[calls[0][@"payload"]length]==0);
    // Every answer of the stream is the live state, saved for the next launch; repeats and junk change nothing.
    // Offline access is on by default with Pixie: the first answer of an install turns it on. Spotify refuses here
    // (no reply), so it is not marked applied and waits for the next launch: one attempt per launch.
    stream(NSData.data,nil);
    assert(SAPOfflineAccessLastState()==0&&changes==1&&[defaults integerForKey:@"PixieOfflineAccess"]==1);
    assert(commands.count==1&&[commands[0][@"method"]isEqual:@"SetOfflinePlaybackAllowed"]&&SAPProtoNumber(SAPProtoFields(commands[0][@"payload"]),1,0)==1);
    spin();assert(![defaults boolForKey:@"PixieOfflineAccessDefaultApplied"]);
    stream(join(@[SAPProtoInteger(1,1),SAPProtoInteger(3,1)]),nil);stream(bad,nil);
    assert(SAPOfflineAccessLastState()==0&&changes==1);
    stream(join(@[SAPProtoInteger(1,1),SAPProtoInteger(2,1)]),nil);
    assert(SAPOfflineAccessLastState()==1&&changes==2&&[defaults integerForKey:@"PixieOfflineAccess"]==2);
    SAPOfflineAccessObserve();assert(calls.count==1);   // one stream at a time
    stream(NSData.data,nil);stream(join(@[SAPProtoInteger(1,1),SAPProtoInteger(2,1)]),nil);
    assert(commands.count==1&&![defaults boolForKey:@"PixieOfflineAccessDefaultApplied"]);   // no second attempt this launch
    puts("PASS Offline access follows Spotify's own status stream, starts from the last launch, is saved for the next and is turned on by default until Spotify accepts");

    // Changing it is Spotify's own switch command, once, with the requested value; a refusal keeps the last state.
    SAPDiagnosticsSetEnabled(YES);   // the journal records actions only with diagnostics on
    commandReply=nil;
    __block NSNumber *accepted;SAPOfflineAccessSet(NO,^(BOOL ok,__unused NSString *error){accepted=@(ok);});waitFor(^BOOL{return accepted!=nil;});
    assert(!accepted.boolValue&&SAPOfflineAccessLastState()==1&&commands.count==2&&SAPProtoNumber(SAPProtoFields(commands[1][@"payload"]),1,1)==0);
    commandReply=SAPProtoInteger(1,1);accepted=nil;
    SAPOfflineAccessSet(NO,^(BOOL ok,__unused NSString *error){accepted=@(ok);});waitFor(^BOOL{return accepted!=nil;});
    assert(accepted.boolValue&&SAPOfflineAccessLastState()==0&&changes==5&&[commands[2][@"method"]isEqual:@"SetOfflinePlaybackAllowed"]);
    assert([actions.lastObject[@"name"]isEqual:@"offline_access_set"]&&![actions.lastObject[@"facts"][@"enabled"]boolValue]);
    accepted=nil;SAPOfflineAccessSet(YES,^(BOOL ok,__unused NSString *error){accepted=@(ok);});waitFor(^BOOL{return accepted!=nil;});
    assert(accepted.boolValue&&SAPOfflineAccessLastState()==1&&SAPProtoNumber(SAPProtoFields(commands[3][@"payload"]),1,0)==1);
    SAPDiagnosticsSetEnabled(NO);
    puts("PASS Offline access is changed through Spotify's own switch command; a refusal keeps the last state");

    // GetTracks { query { sort_by = ADD_TIME_DESC, range { length } }, policy { track { link, name, length }, add_time, artist { name } } }
    NSArray *request=SAPProtoFields(SAPOfflineBackupTracksRequest(1));
    NSArray *query=SAPProtoFields(SAPProtoData(request,1)),*policy=SAPProtoFields(SAPProtoData(request,2));
    assert(SAPProtoNumber(query,2,0)==14&&SAPProtoNumber(SAPProtoFields(SAPProtoData(query,3)),2,0)==1);
    NSArray *track=SAPProtoFields(SAPProtoData(policy,1));
    assert(SAPProtoNumber(track,2,0)==1&&SAPProtoNumber(track,3,0)==1&&SAPProtoNumber(track,4,0)==1&&SAPProtoNumber(policy,3,0)==1);
    // The count: unfiltered_length when present, else the returned rows; refusals and junk are -1, never 0.
    assert(SAPOfflineBackupTrackCount(tracksReply(200,1,@123))==123);
    assert(SAPOfflineBackupTrackCount(tracksReply(0,1,@0))==0);
    assert(SAPOfflineBackupTrackCount(tracksReply(0,2,nil))==2);
    assert(SAPOfflineBackupTrackCount(tracksReply(204,0,nil))==0);
    assert(SAPOfflineBackupTrackCount(tracksReply(199,1,@5))==-1&&SAPOfflineBackupTrackCount(tracksReply(500,1,@5))==-1&&SAPOfflineBackupTrackCount(tracksReply(-3,0,nil))==-1);
    assert(SAPOfflineBackupTrackCount(bad)==-1&&SAPOfflineBackupTrackCount(nil)==-1);
    // One read-only call by service name; the last good count is kept when a later read fails.
    assert(SAPOfflineBackupLastCount()==-1);
    replies[@"GetTracks"]=@[tracksReply(200,1,@42),NSNull.null];
    __block NSInteger got=-2;SAPOfflineBackupRefreshCount(^(NSInteger count){got=count;});waitFor(^BOOL{return got!=-2;});
    assert(got==42&&SAPOfflineBackupLastCount()==42);
    assert([calls.lastObject[@"service"]isEqual:@"spotify.offline_playable_cache_esperanto.proto.OfflinePlayableCache"]&&[calls.lastObject[@"method"]isEqual:@"GetTracks"]);
    replies[@"GetTracks"]=@[NSNull.null,@"timeout"];
    got=-2;SAPOfflineBackupRefreshCount(^(NSInteger count){got=count;});waitFor(^BOOL{return got!=-2;});
    assert(got==-1&&SAPOfflineBackupLastCount()==42);
    puts("PASS the count reads unfiltered_length in one read-only GetTracks call; refusals and failed reads keep the last count");

    // The backup page's entry points open while Offline access is on; Spotify's own yes is kept.
    assert(!SAPOfflineBackupHookEntry());
    Class provider=objc_allocateClassPair(NSObject.class,"_TtC25Offline_PlayableCacheImpl47PlayableCacheAvailabilityProviderImplementation",0);
    class_addMethod(provider,NSSelectorFromString(@"isAvailable"),(IMP)fakeSpotifyAnswer,"B16@0:8");
    class_addMethod(provider,NSSelectorFromString(@"isAvailableAndWithEnoughContent"),(IMP)fakeSpotifyAnswer,"B16@0:8");
    objc_registerClassPair(provider);
    assert(!SAPOfflineBackupHookEntry());   // the curation handler is still missing: retried later
    Class curation=objc_allocateClassPair(NSObject.class,"_TtC25Offline_PlayableCacheImpl42PlayableCacheCurationHandlerImplementation",0);
    class_addMethod(curation,NSSelectorFromString(@"isCurated"),(IMP)fakeSpotifyAnswer,"B16@0:8");
    objc_registerClassPair(curation);
    assert(SAPOfflineBackupHookEntry());
    BOOL (*ask)(id,SEL)=(void *)objc_msgSend;
    NSArray *asks=@[@[[provider new],@"isAvailable"],@[[provider new],@"isAvailableAndWithEnoughContent"],@[[curation new],@"isCurated"]];
    for(NSArray *pair in asks){
        SEL sel=NSSelectorFromString(pair[1]);
        fakeAnswer=NO;stream(SAPProtoInteger(2,1),nil);assert(ask(pair[0],sel));    // on: opens
        stream(NSData.data,nil);assert(!ask(pair[0],sel));                          // off: Spotify's no stands
        fakeAnswer=YES;assert(ask(pair[0],sel));                                    // Spotify's own yes is kept
    }
    puts("PASS the backup entry points open while Offline access is on and keep Spotify's own yes");

    [NSNotificationCenter.defaultCenter removeObserver:observer];
    [defaults removeObjectForKey:@"PixieOfflineAccess"];[defaults removeObjectForKey:@"PixieOfflineAccessDefaultApplied"];
    return 0;
}}
