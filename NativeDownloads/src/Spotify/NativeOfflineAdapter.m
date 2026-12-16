#import "SAPLog.h"
#import "OfflineLyrics.h"
#include "TargetProfile.h"
#import "Localization.h"
#import "NativeOffline.h"
#import "NativeRestrictionsPatch.h"
#import "RestrictionSetterShape.h"
#import "OfflineLimits.h"
#import "TrackJournal.h"
#import "Diagnostics.h"
#import "DownloadCompatibility.h"
#import "TrackDownload.h"
#import "Deadline.h"
#import "DiagnosticTrace.h"
#import "NativeTracePatch.h"
#import "NativeSetupStatus.h"
#import "NativeAlbumCommand.h"
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <mach/mach.h>
#import <mach-o/loader.h>
#import <mach-o/dyld.h>
#import <dlfcn.h>
#import <os/lock.h>
#include <stdatomic.h>
#include <stdint.h>
#include <string.h>

static __weak id nativeWrapper;
static BOOL hookInstalled, queueHookInstalled, entityHookInstalled, iconHookInstalled;
static void (*originalMakeEntity)(id,SEL,id,id);
static void (*originalMakeEntityOnly)(id,SEL,id);
static void (*originalResetEntity)(id,SEL,id);
static NSInteger (*originalSyncStatus)(id,SEL,id);
static void *(*originalInit)(void *,SEL,void *,void *,void *,void *);
static unsigned long long (*originalStateForTrack)(id,SEL,id);
static os_unfair_lock stateLock=OS_UNFAIR_LOCK_INIT;
static NSDictionary *snapshot;
static const uint8_t supportedUUID[]=SAP_SPOTIFY_UUID_BYTES;
@interface SAPNativePreparation : NSObject {
    atomic_bool _finished;
}
@property(nonatomic,copy) void (^completion)(BOOL,NSString *);
@property(nonatomic) SAPTraceID traceOperation;
- (BOOL)finished;
- (void)finish:(BOOL)ready reason:(NSString *)reason report:(NSDictionary *)report;
@end
@implementation SAPNativePreparation
- (instancetype)init { if((self=[super init]))atomic_init(&_finished,false);return self; }
- (BOOL)finished { return atomic_load(&_finished); }
- (void)finish:(BOOL)ready reason:(NSString *)reason report:(NSDictionary *)report {
    bool wasFinished=false;
    if(!atomic_compare_exchange_strong(&_finished,&wasFinished,true))return;
    SAP_TRACE("native_setup","completed",self.traceOperation,@{@"local_prepared":@(ready),@"authorization_checked":@NO,@"reason":reason?:@"",
        @"before":report[@"before"]?:@{},@"after":report[@"after"]?:@{},@"changed":report[@"changed"]?:@NO});
    NSMutableDictionary *value=[report mutableCopy]?:[NSMutableDictionary dictionary];
    value[@"local_prepared"]=@(ready);value[@"authorization_checked"]=@NO;value[@"reason"]=reason?:@"";
    NSMutableDictionary *quota=[(value[@"after"]?:value[@"before"]) mutableCopy]?:[NSMutableDictionary dictionary];
    quota[@"local_prepared"]=@(ready);quota[@"authorization_checked"]=@NO;quota[@"reason"]=reason?:@"";quota[@"changed"]=value[@"changed"]?:@NO;
    SAPJournalNoteQuota(quota);
    SAP_JOURNAL_ACTION(@"native_setup_result",@{@"local_prepared":@(ready),@"authorization_checked":@NO,@"reason":reason?:@"",
        @"before":value[@"before"]?:@{},@"after":value[@"after"]?:@{},
        @"quota_values_changed":value[@"changed"]?:@NO});
    os_unfair_lock_lock(&stateLock);snapshot=[value copy];os_unfair_lock_unlock(&stateLock);
    dispatch_async(dispatch_get_main_queue(),^{
        void (^callback)(BOOL,NSString *)=self.completion;self.completion=nil;
        if(callback)callback(ready,reason);
    });
}
@end

static BOOL readMemory(uintptr_t address,void *out,size_t size) {
    vm_size_t copied=0;
    return address && vm_read_overwrite(mach_task_self(),address,size,(vm_address_t)out,&copied)==KERN_SUCCESS && copied==size;
}
static BOOL supportedImage(uintptr_t image) {
    struct mach_header_64 header;
    if(!readMemory(image,&header,sizeof(header))||header.magic!=MH_MAGIC_64||header.ncmds>1024||header.sizeofcmds>1048576)return NO;
    uintptr_t cursor=image+sizeof(header),end=cursor+header.sizeofcmds;
    for(unsigned i=0;i<header.ncmds;i++) {
        struct load_command command;
        if(cursor>end||end-cursor<sizeof(command)||!readMemory(cursor,&command,sizeof(command))||command.cmdsize<sizeof(command)||command.cmdsize>end-cursor)return NO;
        if(command.cmd==LC_UUID) {
            struct uuid_command uuid;
            return command.cmdsize>=sizeof(uuid)&&readMemory(cursor,&uuid,sizeof(uuid))&&!memcmp(uuid.uuid,supportedUUID,sizeof(supportedUUID));
        }
        cursor+=command.cmdsize;
    }
    return NO;
}

// The build writes a fixed argument: 0 (traced or plain "mov w2, #0") or the
// original 1. No build installs a runtime selector, so 2 is never returned.
// -1 means these executable bytes are unknown and must not be used.
static int keyModeKind(uintptr_t image) {
    uint32_t instruction=0;
    if(!image || !readMemory(image+SAPTraceRequestOffset,&instruction,sizeof(instruction)))return -1;
    if(instruction==UINT32_C(0x52800002))return 0;
    if(instruction==UINT32_C(0x52800022))return 1;
    if(!memcmp(&instruction,SAPTraceRequestHead,sizeof(SAPTraceRequestHead))) {
        uint8_t trace[sizeof(SAPTraceRequestCode)];
        if(readMemory(image+SAPTraceRequestCaveOffset,trace,sizeof(trace))&&!memcmp(trace,SAPTraceRequestCode,sizeof(trace)))return 0;
    }
    return -1;
}
static int installedKeyModeKind(void) {
    uint32_t count=_dyld_image_count();
    for(uint32_t i=0;i<count;i++) {
        const char *path=_dyld_get_image_name(i);
        if(!path || strcmp(strrchr(path,'/')?strrchr(path,'/')+1:path,"Spotify"))continue;
        uintptr_t image=(uintptr_t)_dyld_get_image_header(i);
        if(supportedImage(image))return keyModeKind(image);
    }
    return -1;
}
// Diagnostics only: which argument the build wrote at Spotify's offline key request.
// The build fixes it at 0; there is no runtime choice. On a Spotify build without a
// target profile the call site is not known here, so the mode is reported as -1.
NSDictionary *SAPKeyRequestModeReport(void) {
    SAPInstallNativeOffline();
    int kind=installedKeyModeKind();
    BOOL tracedFixedZero=NO;
    for(unsigned i=0;i<_dyld_image_count();i++){
        const char *p=_dyld_get_image_name(i);if(!p||strcmp(strrchr(p,'/')?strrchr(p,'/')+1:p,"Spotify"))continue;
        uintptr_t image=(uintptr_t)_dyld_get_image_header(i);uint32_t word=0;
        if(kind==0&&supportedImage(image)&&readMemory(image+SAPTraceRequestOffset,&word,sizeof(word)))tracedFixedZero=!memcmp(&word,SAPTraceRequestHead,sizeof(SAPTraceRequestHead));
    }
    return @{@"offline_key_request_mode":@(kind),
             @"configuration_source":tracedFixedZero?@"verified_static_trace_argument":kind==0||kind==1?@"verified_direct_instruction":@"unverified"};
}
static NSString *urlText(id value) {
    if([value respondsToSelector:@selector(absoluteString)])return [value absoluteString];
    return [value isKindOfClass:NSString.class]?value:nil;
}
// ---- The offline manager and its restriction setter, located with no target profile ----
// The setter is a virtual method of Spotify's C++ offline manager. Its address, vtable slot and the
// manager's field offsets move between Spotify builds; its prologue (or Pixie's guard in front of it)
// and the instructions that load the stored limits do not. Everything below is read through
// vm_read and checked against those shapes before use; nothing is written to Spotify's memory.
static _Atomic(uintptr_t) restrictionSetterCache=ATOMIC_VAR_INIT(0);
static atomic_bool unguardedRetriesScheduled=ATOMIC_VAR_INIT(false);
typedef void (*SAPRestrictionSetter)(void *,int32_t,int32_t,int32_t,int32_t,int32_t);

// The wrapper's C++ manager is alive when its vtable and first method resolve inside one image.
// The app's invalidate method clears wrapper+8, so callers read this only on the manager's queue.
static BOOL managerIdentity(id wrapper,uintptr_t *pointer,uintptr_t *table,uintptr_t *image) {
    uintptr_t firstMethod=0;
    if(!wrapper||!readMemory((uintptr_t)(__bridge void *)wrapper+8,pointer,8)||!*pointer||
       !readMemory(*pointer,table,8)||!*table)return NO;
    Dl_info info={0},methodInfo={0};
    if(!dladdr((void *)*table,&info)||!info.dli_fbase)return NO;
    if(!readMemory(*table,&firstMethod,sizeof(firstMethod))||!dladdr((void *)firstMethod,&methodInfo)||
       methodInfo.dli_fbase!=info.dli_fbase)return NO;
    *image=(uintptr_t)info.dli_fbase;
    return YES;
}
static BOOL nativeManagerPresent(id wrapper) {
    uintptr_t pointer=0,table=0,image=0;
    return managerIdentity(wrapper,&pointer,&table,&image);
}
static BOOL codeInImage(uintptr_t address,uintptr_t image) {
    Dl_info info={0};
    return address && !(address&3) && dladdr((void *)address,&info) && (uintptr_t)info.dli_fbase==image;
}
// 0: not the setter; 1: the setter's own prologue; 2: the setter behind Pixie's build-time guard.
static int setterShape(uintptr_t address,uintptr_t image) {
    uint8_t code[16];
    if(!codeInImage(address,image)||!readMemory(address,code,sizeof(code)))return 0;
    if(SAPRestrictionSetterOriginal(code))return 1;
    uint32_t head;memcpy(&head,code,4);
    uintptr_t stub=0;uint8_t guard[SAPRestrictionGuardBytes];
    if(!SAPBranchTarget(head,address,&stub)||!codeInImage(stub,image)||!readMemory(stub,guard,sizeof(guard)))return 0;
    return SAPRestrictionSetterGuarded(code,address,guard,sizeof(guard),stub)?2:0;
}
static BOOL imageTextRange(uintptr_t image,uintptr_t *base,size_t *size) {
    struct mach_header_64 header;
    if(!readMemory(image,&header,sizeof(header))||header.magic!=MH_MAGIC_64||header.ncmds>1024||header.sizeofcmds>1048576)return NO;
    uintptr_t cursor=image+sizeof(header),end=cursor+header.sizeofcmds;
    for(unsigned i=0;i<header.ncmds;i++) {
        struct load_command command;
        if(cursor>end||end-cursor<sizeof(command)||!readMemory(cursor,&command,sizeof(command))||
           command.cmdsize<sizeof(command)||command.cmdsize>end-cursor)return NO;
        if(command.cmd==LC_SEGMENT_64&&command.cmdsize>=sizeof(struct segment_command_64)) {
            struct segment_command_64 segment;
            if(!readMemory(cursor,&segment,sizeof(segment)))return NO;
            if(!strncmp(segment.segname,"__TEXT",16)){*base=image;*size=(size_t)segment.vmsize;return YES;}
        }
        cursor+=command.cmdsize;
    }
    return NO;
}
// Last resort when no vtable slot matches: the one function in Spotify's text with the setter's prologue.
static uintptr_t findRestrictionSetterInImage(uintptr_t image) {
    // The scan covers all of Spotify's code (~250 MB); its answer cannot change within a launch.
    static _Atomic(uintptr_t) scannedImage=ATOMIC_VAR_INIT(0),scanResult=ATOMIC_VAR_INIT(0);
    if(atomic_load(&scannedImage)==image)return atomic_load(&scanResult);
    uintptr_t base=0,found=0;size_t size=0;
    if(!imageTextRange(image,&base,&size)||size<16)return 0;
    const uint8_t *bytes=(const uint8_t *)base;
    for(size_t offset=0;offset+16<=size;offset+=4)
        if(SAPRestrictionSetterOriginal(bytes+offset)){found=base+offset;break;}
    atomic_store(&scanResult,found);atomic_store(&scannedImage,image);
    return found;
}
// Find the setter from the live manager: the cached result, the slots seen in 9.2.x (69, then 65), the
// whole table, then the image. Only an address whose code has the setter's shape is accepted.
static uintptr_t locateRestrictionSetter(uintptr_t table,uintptr_t image,int *shape,NSString **source) {
    uintptr_t setter=atomic_load_explicit(&restrictionSetterCache,memory_order_relaxed);
    if(setter&&(*shape=setterShape(setter,image))){*source=@"cache";return setter;}
    setter=0;*shape=0;
    static const unsigned preferred[]={69,65};
    for(unsigned i=0;!setter&&i<sizeof(preferred)/sizeof(preferred[0]);i++) {
        uintptr_t candidate=0;
        if(readMemory(table+preferred[i]*8,&candidate,sizeof(candidate))&&(*shape=setterShape(candidate,image))) {
            setter=candidate;*source=[NSString stringWithFormat:@"vtable[%u]",preferred[i]];
        }
    }
    for(unsigned slot=0;!setter&&slot<128;slot++) {
        uintptr_t candidate=0;
        if(readMemory(table+slot*8,&candidate,sizeof(candidate))&&(*shape=setterShape(candidate,image))) {
            setter=candidate;*source=[NSString stringWithFormat:@"vtable[%u]",slot];
        }
    }
    if(!setter) {
        uintptr_t candidate=findRestrictionSetterInImage(image);
        if(candidate&&(*shape=setterShape(candidate,image))){setter=candidate;*source=@"image-scan";}
    }
    if(!setter) {
        SAPLog(@"[Pixie] restriction setter not found: vtable=0x%llx image=0x%llx",(unsigned long long)table,(unsigned long long)image);
        return 0;
    }
    atomic_store_explicit(&restrictionSetterCache,setter,memory_order_relaxed);
    SAPLog(@"[Pixie] restriction setter: source=%@ setter=0x%llx guarded=%d image=0x%llx",*source,
        (unsigned long long)(setter-image+UINT64_C(0x100000000)),*shape==2,(unsigned long long)image);
    return setter;
}
// Diagnostics: the setter this launch located (0 until Pixie has looked at the offline manager).
uintptr_t SAPRestrictionSetterAddress(void) {
    return atomic_load_explicit(&restrictionSetterCache,memory_order_relaxed);
}
static NSString *imageAddress(uintptr_t address,uintptr_t image) {
    return [NSString stringWithFormat:@"0x%llx",(unsigned long long)(address-image+UINT64_C(0x100000000))];
}
static BOOL nativeState(id wrapper,void **manager,uintptr_t *image,NSMutableDictionary *out) {
    uintptr_t pointer=0,table=0;
    if(!managerIdentity(wrapper,&pointer,&table,image))return NO;
    out[@"manager_vtable_va"]=imageAddress(table,*image);
    int shape=0;NSString *source=nil;
    uintptr_t setter=locateRestrictionSetter(table,*image,&shape,&source);
    if(!setter)return NO;
    out[@"restriction_setter_va"]=imageAddress(setter,*image);out[@"restriction_setter_source"]=source;
    out[@"restriction_guard_active"]=@(shape==2);
    // The setter's first instruction may be the guard's branch; the limit loads come after it.
    uint32_t words[64];uint32_t base=0;
    if(!readMemory(setter+4,words,sizeof(words))||!SAPRestrictionFieldBase(words,sizeof(words)/sizeof(words[0]),&base))return NO;
    out[@"restriction_fields_offset"]=[NSString stringWithFormat:@"0x%x",base];
    // The key-request call site is only known (and checked) on a build with a target profile.
    BOOL profiled=supportedImage(*image);
    out[@"key_mode_checked"]=@(profiled);
    if(profiled)out[@"offline_key_request_mode"]=@(keyModeKind(*image));
    // current tracks, current episodes, track limit, duration, episode limit, episode duration, ABP duration.
    // The slot-reserving function compares the live counters against these limits before it returns
    // TOO_MANY_TRACKS(19).
    uint8_t data[0x30];
    if(!readMemory(pointer+base,data,sizeof(data)))return NO;
    int32_t currentTracks,currentEpisodes,tracks,episodes;int64_t duration,episodeDuration,abpDuration;
    memcpy(&currentTracks,data,4);memcpy(&currentEpisodes,data+4,4);memcpy(&tracks,data+8,4);
    memcpy(&duration,data+0x10,8);memcpy(&episodes,data+0x18,4);
    memcpy(&episodeDuration,data+0x20,8);memcpy(&abpDuration,data+0x28,8);
    if(currentTracks<0||currentEpisodes<0||tracks<0||episodes<0||duration<0||duration>INT32_MAX||episodeDuration<0||episodeDuration>INT32_MAX||abpDuration<0||abpDuration>INT32_MAX)return NO;
    out[@"current_tracks"]=@(currentTracks);out[@"current_episodes"]=@(currentEpisodes);
    out[@"music_limit"]=@(tracks);out[@"music_duration_seconds"]=@(duration);
    out[@"episode_limit"]=@(episodes);out[@"episode_duration_seconds"]=@(episodeDuration);out[@"abp_duration_seconds"]=@(abpDuration);
    out[@"supported_build"]=@YES;*manager=(void *)pointer;
    return YES;
}
// When the manager's field layout cannot be confirmed, the setter can still be called with Pixie's
// limits; Spotify keeps its own episode policy values only when they could be read, so defaults are used.
static BOOL raiseWithoutLayout(id wrapper,void **manager) {
    uintptr_t pointer=0,table=0,image=0;int shape=0;NSString *source=nil;
    if(!managerIdentity(wrapper,&pointer,&table,&image))return NO;
    uintptr_t setter=locateRestrictionSetter(table,image,&shape,&source);
    if(!setter)return NO;
    static const int32_t episodeExpirySeconds=2592000,episodeLimit=50000,abpExpirySeconds=2592000;
    ((SAPRestrictionSetter)setter)((void *)pointer,(int32_t)SAPMinimumMusicDurationSeconds,(int32_t)SAPMinimumTrackLimit,
        episodeExpirySeconds,episodeLimit,abpExpirySeconds);
    *manager=(void *)pointer;
    return YES;
}
static void requestQuotaRaise(NSString *trigger) {
    SAPPrepareNativeOffline(^BOOL{return YES;}, ^(BOOL ready, NSString *reason){
        SAPLog(@"[Pixie] offline-quota check (%@): ready=%d reason=%@", trigger, ready, reason);
    });
}
// Without the build-time guard, Spotify's own restriction snapshot shortly after launch (max_tracks=0 on a
// free account) replaces Pixie's limits. Re-apply twice after that update, once per launch; returning to the
// app and every Pixie download re-apply them as well.
static void scheduleUnguardedRetries(void) {
    if(atomic_exchange_explicit(&unguardedRetriesScheduled,true,memory_order_relaxed))return;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(500*NSEC_PER_MSEC)),dispatch_get_main_queue(),^{requestQuotaRaise(@"unguarded restriction retry");});
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(2*NSEC_PER_SEC)),dispatch_get_main_queue(),^{requestQuotaRaise(@"unguarded restriction retry");});
}
static void *captureInit(void *self,SEL sel,void *scheduler,void *manager,void *sync,void *metadata) {
    SAPTraceHookCalled(object_getClass((__bridge id)self),sel);
    SAP_TRACE("native_manager","initializer_invoked",SAPTraceCurrentOperation(),@{@"scheduler_present":@(scheduler!=NULL),@"offline_manager_present":@(manager!=NULL)});
    // Raw pointers preserve the init method's retained-result/consumed-self ABI.
    void *result=originalInit(self,sel,scheduler,manager,sync,metadata);
    if(result) {
        nativeWrapper=(__bridge id)result;
        // Previously the track/duration quota was only raised on demand, from the
        // single-track probe button. Spotify's own playlist download UI never went
        // through that path, so it kept whatever small limit the account synced.
        // Apply the raise as soon as the native manager exists, before any download starts.
        requestQuotaRaise(@"native manager ready");
    }
    return result;
}
static BOOL methodSignature(Class cls,SEL sel,unsigned arguments,char returns,Method *out) {
    *out=class_getInstanceMethod(cls,sel);
    if(!*out||method_getNumberOfArguments(*out)!=arguments)return NO;
    char type[16];method_getReturnType(*out,type,sizeof(type));return type[0]==returns;
}
void SAPInstallNativeOffline(void) {
#if SAP_JAILBREAK
    extern NSDictionary *SAPJailbreakSupportReport(void);
    if(![SAPJailbreakSupportReport()[@"native_patches_ready"]boolValue])return;
#endif
    static dispatch_once_t once;
    dispatch_once(&once,^{
        Class cls=NSClassFromString(@"SPTOfflineManagerImplementation");
        if(!cls)return;
        SEL selector=NSSelectorFromString(@"initWithScheduler:offlineManager:syncManager:metadataModel:");
        Method method=class_getInstanceMethod(cls,selector);char type[16];
        if(method&&method_getNumberOfArguments(method)==6) {
            method_getReturnType(method,type,sizeof(type));
            if(type[0]=='@') {
                originalInit=(void *)method_getImplementation(method);
                class_replaceMethod(cls,selector,(IMP)captureInit,method_getTypeEncoding(method));hookInstalled=YES;
                SAPTraceRegisterHook(cls,selector,(IMP)captureInit,(IMP)originalInit);
            }
        }
        // Observes the exact call Spotify's playlist rows use to pick a download icon
        // (native-download-api.md: stateForTrackWithURL:, Q24@0:8@16). Read-only: the
        // original return value is always passed through unchanged.
        SEL stateSelector=NSSelectorFromString(@"stateForTrackWithURL:");Method stateMethod;
        if(methodSignature(cls,stateSelector,3,'Q',&stateMethod)) {
            originalStateForTrack=(void *)method_getImplementation(stateMethod);
            IMP replacement=imp_implementationWithBlock(^unsigned long long(id receiver,id url){
                SAPTraceHookCalled(object_getClass(receiver),stateSelector);
                unsigned long long result=originalStateForTrack(receiver,stateSelector,url);
                if(SAPDiagnosticsEnabled())SAPJournalNoteRowState(urlText(url),(NSUInteger)result);
                return result;
            });
            if(!class_addMethod(cls,stateSelector,replacement,method_getTypeEncoding(stateMethod)))
                class_replaceMethod(cls,stateSelector,replacement,method_getTypeEncoding(stateMethod));
            queueHookInstalled=YES;
            SAPTraceRegisterHook(cls,stateSelector,replacement,(IMP)originalStateForTrack);
        }
        // Кнопка «Скачать» на плейлисте/альбоме: полный список треков, которые Spotify
        // действительно отправил в офлайн (analysis/native-download-api.md).
        SEL entitySelector=NSSelectorFromString(@"makeEntityAvailableOfflineWithURL:trackURLs:");Method entityMethod;
        if(methodSignature(cls,entitySelector,4,'v',&entityMethod)) {
            originalMakeEntity=(void *)method_getImplementation(entityMethod);
            IMP replacement=imp_implementationWithBlock(^(id receiver,id url,id trackURLs){
                SAPTraceHookCalled(object_getClass(receiver),entitySelector);
                SAPTraceID trace=SAPTraceIsActive()?SAPTraceBegin(@"native_entity_download",@"spotify_ui",@{@"uri":urlText(url)?:@"",@"track_count":@([trackURLs isKindOfClass:NSArray.class]?[trackURLs count]:0)}):0;
                if(SAPDiagnosticsEnabled())SAPJournalNoteEntityRequest(urlText(url),trackURLs);
                SAP_JOURNAL_ACTION(@"native_entity_add_called",@{@"entity_uri":urlText(url)?:@"",
                    @"track_count":@([trackURLs isKindOfClass:NSArray.class]?[(NSArray *)trackURLs count]:0),
                    @"result_observed":@NO});
                SAPTraceWithOperation(trace,^{originalMakeEntity(receiver,entitySelector,url,trackURLs);});
                SAPRequestOfflineLyrics(urlText(url),[trackURLs isKindOfClass:NSArray.class]?trackURLs:nil);
                SAP_TRACE("native_entity","handler_returned",trace,@{@"download_completion_confirmed":@NO});
            });
            class_replaceMethod(cls,entitySelector,replacement,method_getTypeEncoding(entityMethod));entityHookInstalled=YES;
            SAPTraceRegisterHook(cls,entitySelector,replacement,(IMP)originalMakeEntity);
        }
        SEL entityOnly=NSSelectorFromString(@"makeEntityAvailableOfflineWithURL:");Method entityOnlyMethod;
        if(methodSignature(cls,entityOnly,3,'v',&entityOnlyMethod)) {
            originalMakeEntityOnly=(void *)method_getImplementation(entityOnlyMethod);
            IMP replacement=imp_implementationWithBlock(^(id receiver,id url){
                SAPTraceHookCalled(object_getClass(receiver),entityOnly);
                SAPTraceID trace=SAPTraceIsActive()?SAPTraceBegin(@"native_entity_download",@"spotify_ui",@{@"uri":urlText(url)?:@""}):0;
                if(SAPDiagnosticsEnabled())SAPJournalNoteEntityRequest(urlText(url),nil);
                SAP_JOURNAL_ACTION(@"native_entity_add_called",@{@"entity_uri":urlText(url)?:@"",
                    @"track_count":NSNull.null,@"result_observed":@NO});
                SAPTraceWithOperation(trace,^{originalMakeEntityOnly(receiver,entityOnly,url);});
                SAPRequestOfflineLyrics(urlText(url),nil);
                SAP_TRACE("native_entity","handler_returned",trace,@{@"download_completion_confirmed":@NO});
            });
            class_replaceMethod(cls,entityOnly,replacement,method_getTypeEncoding(entityOnlyMethod));
            SAPTraceRegisterHook(cls,entityOnly,replacement,(IMP)originalMakeEntityOnly);
        }
        SEL resetSelector=NSSelectorFromString(@"resetEntityOfflineAvailabilityWithURL:");Method resetMethod;
        if(methodSignature(cls,resetSelector,3,'v',&resetMethod)) {
            originalResetEntity=(void *)method_getImplementation(resetMethod);
            IMP replacement=imp_implementationWithBlock(^(id receiver,id url){
                SAPTraceHookCalled(object_getClass(receiver),resetSelector);
                SAPTraceID trace=SAPTraceIsActive()?SAPTraceBegin(@"native_entity_remove",@"spotify_ui",@{@"uri":urlText(url)?:@""}):0;
                if(SAPDiagnosticsEnabled())SAPJournalNoteEntityReset(urlText(url));
                SAP_JOURNAL_ACTION(@"native_entity_remove_called",@{@"entity_uri":urlText(url)?:@"",
                    @"result_observed":@NO});
                SAPTraceWithOperation(trace,^{originalResetEntity(receiver,resetSelector,url);});
                SAPRemoveOfflineLyrics(urlText(url),nil);
                SAP_TRACE("native_entity","handler_returned",trace,@{@"removal_completion_confirmed":@NO});
            });
            class_replaceMethod(cls,resetSelector,replacement,method_getTypeEncoding(resetMethod));
            SAPTraceRegisterHook(cls,resetSelector,replacement,(IMP)originalResetEntity);
        }
        // Значок, который получает строка списка: 0 нет, 1 ожидание, 2 идёт, 3 скачан, 4 ошибка.
        Class iconClass=NSClassFromString(@"SPTFreeTierOfflineStatusUpdatingContentOperation");
        SEL iconSelector=NSSelectorFromString(@"offlineSyncStatusForURL:");Method iconMethod;
        if(iconClass&&methodSignature(iconClass,iconSelector,3,'q',&iconMethod)) {
            originalSyncStatus=(NSInteger (*)(id,SEL,id))method_getImplementation(iconMethod);
            IMP replacement=imp_implementationWithBlock(^NSInteger(id receiver,id url){
                SAPTraceHookCalled(object_getClass(receiver),iconSelector);
                NSInteger status=originalSyncStatus(receiver,iconSelector,url);
                if(SAPDiagnosticsEnabled())SAPJournalNoteUIStatus(urlText(url),status);
                return status;
            });
            if(!class_addMethod(iconClass,iconSelector,replacement,method_getTypeEncoding(iconMethod)))
                class_replaceMethod(iconClass,iconSelector,replacement,method_getTypeEncoding(iconMethod));
            iconHookInstalled=YES;
            SAPTraceRegisterHook(iconClass,iconSelector,replacement,(IMP)originalSyncStatus);
        }
        // Spotify can resync the real server-granted quota later (e.g. after a restrictions
        // refresh) and lower it again; these two cheap, bounded re-checks catch that instead
        // of leaving the raise as a one-shot applied only at launch.
        dispatch_async(dispatch_get_main_queue(),^{
            [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationDidBecomeActiveNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) {
                requestQuotaRaise(@"foreground");
            }];
        });
        // Sampling is read-only, every 30 seconds while a journal session is active.
        // No permanent quota timer and no periodic setter invocation.
        SAPJournalSetQuotaSampler(^{SAPSampleNativeOffline();});
    });
}
BOOL SAPSubmitNativeAlbumDownload(NSString *albumURI,NSArray<NSString *> *trackURIs,NSString **reason) {
    SAPInstallNativeOffline();
    id wrapper=nativeWrapper;NSString *failure=nil;
    SAP_JOURNAL_ACTION(@"artist_native_album_handler_requested",@{@"album_uri":albumURI?:@"",@"track_count":@(trackURIs.count),@"automatic_replay":@NO});
    BOOL returned=SAPInvokeNativeAlbumCommand(wrapper,albumURI,trackURIs,&failure);
    SAP_JOURNAL_ACTION(@"artist_native_album_handler_returned",@{@"album_uri":albumURI?:@"",@"handler_returned":@(returned),
        @"track_count":@(trackURIs.count),@"download_completion_confirmed":@NO,@"error":failure?:@""});
    if(reason)*reason=failure;return returned;
}
BOOL SAPResetNativeEntityDownload(NSString *uri,NSString **reason) {
    if(!NSThread.isMainThread){if(reason)*reason=@"The native reset action requires the main thread.";return NO;}
    SAPInstallNativeOffline();
    id wrapper=nativeWrapper;
    SEL selector=NSSelectorFromString(@"resetEntityOfflineAvailabilityWithURL:");
    NSURL *url=[uri isKindOfClass:NSString.class]?[NSURL URLWithString:uri]:nil;
    Method method=class_getInstanceMethod(object_getClass(wrapper),selector);char type[16]={0};
    if(!wrapper||![uri hasPrefix:@"spotify:album:"]||uri.length!=36||!url||!method||method_getNumberOfArguments(method)!=3) {
        if(reason)*reason=@"The native album reset method is unavailable.";return NO;
    }
    method_getReturnType(method,type,sizeof(type));BOOL valid=type[0]=='v';
    method_getArgumentType(method,2,type,sizeof(type));valid=valid&&type[0]=='@';
    if(!valid){if(reason)*reason=@"The native album reset signature does not match.";return NO;}
    @try {((void(*)(id,SEL,id))objc_msgSend)(wrapper,selector,url);}
    @catch(NSException *exception){if(reason)*reason=exception.name;return NO;}
    return YES;
}
void SAPPrepareNativeOffline(BOOL (^stillRequested)(void),void (^completion)(BOOL,NSString *)) {
    SAPInstallNativeOffline();
    SAPNativePreparation *operation=[SAPNativePreparation new];operation.completion=completion;operation.traceOperation=SAPTraceCurrentOperation();
    id wrapper=nativeWrapper;
    if(!wrapper) { [operation finish:NO reason:SAPLocalized(@"the_native_download_manager_is_not") report:nil];return; }
    SEL schedulerSelector=NSSelectorFromString(@"scheduler"),post=NSSelectorFromString(@"postBlock:");
    id scheduler=((id(*)(id,SEL))objc_msgSend)(wrapper,schedulerSelector);
    if(!scheduler||![scheduler respondsToSelector:post]) { [operation finish:NO reason:SAPLocalized(@"the_native_download_manager_queue_is") report:nil];return; }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,5*NSEC_PER_SEC),dispatch_get_main_queue(),^{
        [operation finish:NO reason:SAPLocalized(@"the_download_manager_did_not_reply") report:nil];
    });
    ((void(*)(id,SEL,id))objc_msgSend)(scheduler,post,^{
        if(operation.finished)return;
        if(stillRequested&&!stillRequested()) { [operation finish:NO reason:SAPLocalized(@"preparation_cancelled") report:nil];return; }
        void *manager=NULL;uintptr_t image=0;NSMutableDictionary *before=[NSMutableDictionary dictionary];
        // The app's invalidate method clears wrapper+8. Read it only on its queue.
        if(!nativeState(wrapper,&manager,&image,before)) {
            if(!nativeManagerPresent(wrapper)) { [operation finish:NO reason:SAPLocalized(@"the_native_manager_has_shut_down") report:nil];return; }
            // The manager exists but its limit fields could not be confirmed from the setter's code.
            // Keep its queue, and still raise the limits through the setter when it was found.
            BOOL raised=raiseWithoutLayout(wrapper,&manager);
            if(raised)scheduleUnguardedRetries();
            [operation finish:YES reason:raised?@"This Spotify build's offline manager layout is not verified; raised its native restriction limits through the live manager vtable.":@"This Spotify build's offline manager layout is not verified; using Spotify's own download limits." report:
                @{@"restriction_layout_verified":@NO,@"native_manager_present":@YES,@"quota_setter_invoked":@(raised),@"native_queue":@YES}];
            return;
        }
        // Use Spotify's 10k track quota, including replacing an elevated value
        // retained from an older Pixie build. Duration and episode policy stay separate.
        const int32_t desiredDurationSeconds=SAPMinimumMusicDurationSeconds, desiredTrackLimit=SAPMinimumTrackLimit;
        BOOL changed=[before[@"music_limit"] intValue]!=desiredTrackLimit || [before[@"music_duration_seconds"] longLongValue]<desiredDurationSeconds;
        // nativeState found and cached the setter for this manager just above.
        SAPRestrictionSetter setter=(SAPRestrictionSetter)atomic_load_explicit(&restrictionSetterCache,memory_order_relaxed);
        if(changed && setter) {
            int32_t newDuration=(int32_t)MAX([before[@"music_duration_seconds"] longLongValue],(long long)desiredDurationSeconds);
            int32_t newTrackLimit=desiredTrackLimit;
            setter(manager,newDuration,newTrackLimit,[before[@"episode_duration_seconds"] intValue],[before[@"episode_limit"] intValue],[before[@"abp_duration_seconds"] intValue]);
        }
        if(![before[@"restriction_guard_active"] boolValue])scheduleUnguardedRetries();
        NSMutableDictionary *after=[NSMutableDictionary dictionary];
        BOOL stateValid=nativeState(wrapper,&manager,&image,after);
        NSDictionary *assessment=SAPAssessNativeSetup(after,stateValid);
        [after addEntriesFromDictionary:assessment];
        BOOL ready=[assessment[@"local_prepared"]boolValue];
        BOOL valuesChanged=![[before objectForKey:@"music_limit"]isEqual:[after objectForKey:@"music_limit"]] ||
            ![[before objectForKey:@"music_duration_seconds"]isEqual:[after objectForKey:@"music_duration_seconds"]];
        after[@"quota_setter_invoked"]=@(changed && setter!=NULL);after[@"quota_values_changed"]=@(valuesChanged);
        [operation finish:ready reason:ready?assessment[@"reason"]:[assessment[@"reason"] stringByAppendingString:@"\nNo download request was sent."] report:
            @{@"before":before,@"after":after,@"changed":@(valuesChanged),@"setter_invoked":@(changed && setter!=NULL),@"native_queue":@YES}];
    });
}
void SAPReadNativeOfflineQuota(void (^completion)(NSDictionary *)) {
    if(!NSThread.isMainThread){dispatch_async(dispatch_get_main_queue(),^{SAPReadNativeOfflineQuota(completion);});return;}
    SAPInstallNativeOffline();
    id wrapper=nativeWrapper;
    SEL get=NSSelectorFromString(@"scheduler"),post=NSSelectorFromString(@"postBlock:");
    id scheduler=[wrapper respondsToSelector:get]?((id(*)(id,SEL))objc_msgSend)(wrapper,get):nil;
    if(!scheduler || ![scheduler respondsToSelector:post]) {
        if(completion)completion(@{@"read_status":@"unavailable",@"error":@"Native manager queue is unavailable"});return;
    }
    __block BOOL finished=NO;__block dispatch_source_t timeout;
    void (^finish)(NSDictionary *)=^(NSDictionary *result){
        if(finished)return;finished=YES;
        if(timeout){dispatch_source_cancel(timeout);timeout=nil;}
        if(completion)completion(result);
    };
    timeout=SAPScheduleDeadline(dispatch_get_main_queue(),5,^{finish(@{@"read_status":@"timeout",@"error":@"Native manager did not answer within 5 seconds"});});
    ((void(*)(id,SEL,id))objc_msgSend)(scheduler,post,^{
        NSMutableDictionary *result=[NSMutableDictionary dictionary];void *manager=NULL;uintptr_t image=0;
        BOOL valid=wrapper==nativeWrapper && nativeState(wrapper,&manager,&image,result);
        [result addEntriesFromDictionary:SAPAssessNativeSetup(result,valid)];
        result[@"read_status"]=valid?@"received":@"invalid";
        result[@"observed_at"]=@(NSDate.date.timeIntervalSince1970);result[@"read_only"]=@YES;
        if(!valid)result[@"error"]=@"Native manager identity or state could not be verified";
        dispatch_async(dispatch_get_main_queue(),^{finish(result);});
    });
}
void SAPReadNativeTrackState(NSString *uri) {
    id wrapper=nativeWrapper;
    if(!wrapper || !originalStateForTrack || ![uri hasPrefix:@"spotify:track:"])return;
    // This public wrapper uses scheduler.runBlock: internally. Call it as the UI
    // does, outside that scheduler; never nest a synchronous runBlock inside postBlock.
    void (^read)(void)=^{
        if(wrapper!=nativeWrapper)return;
        NSUInteger legacy=originalStateForTrack(wrapper,NSSelectorFromString(@"stateForTrackWithURL:"),[NSURL URLWithString:uri]);
        SAPJournalNoteRowState(uri,legacy);
    };
    if(NSThread.isMainThread)read();else dispatch_async(dispatch_get_main_queue(),read);
}

void SAPSampleNativeOffline(void) {
    id wrapper=nativeWrapper;
    if(!wrapper) {SAPJournalNoteQuota(@{@"local_prepared":@NO,@"authorization_checked":@NO,@"reason":@"read-only: manager unavailable"});return;}
    SEL getScheduler=NSSelectorFromString(@"scheduler"),post=NSSelectorFromString(@"postBlock:");
    if(![wrapper respondsToSelector:getScheduler])return;
    id scheduler=((id(*)(id,SEL))objc_msgSend)(wrapper,getScheduler);
    if(![scheduler respondsToSelector:post])return;
    ((void(*)(id,SEL,id))objc_msgSend)(scheduler,post,^{
        void *manager=NULL;uintptr_t image=0;NSMutableDictionary *value=[NSMutableDictionary dictionary];
        BOOL valid=nativeState(wrapper,&manager,&image,value);value[@"valid"]=@(valid);
        [value addEntriesFromDictionary:SAPAssessNativeSetup(value,valid)];
        value[@"sample_source"]=@"read_only_native_manager";
        SAPJournalNoteQuota(value);
    });
}
NSDictionary *SAPNativeOfflineReport(void) {
    os_unfair_lock_lock(&stateLock);NSDictionary *state=snapshot;os_unfair_lock_unlock(&stateLock);
    NSMutableDictionary *out=[state mutableCopy]?:[NSMutableDictionary dictionary];
    out[@"hook_installed"]=@(hookInstalled);out[@"wrapper_available"]=@(nativeWrapper!=nil);
    out[@"queue_hook_installed"]=@(queueHookInstalled);out[@"entity_hook_installed"]=@(entityHookInstalled);
    out[@"icon_hook_installed"]=@(iconHookInstalled);
    out[@"key_request_mode"]=SAPKeyRequestModeReport();
    return out;
}
