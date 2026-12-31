#import "SAPLog.h"
#import "CoreLog.h"
#import "Diagnostics.h"
#import "DiagnosticTrace.h"
#import <objc/runtime.h>
#import <objc/message.h>
#include <stdatomic.h>

// The first lines of every launch are kept whatever they say, to show which modules the core reports at all.
static const NSUInteger unfilteredHead=200;
static unsigned long long fileLimit=4*1024*1024;
static dispatch_queue_t writer;
static NSFileHandle *handle;
static unsigned long long fileBytes;
static atomic_uint_fast64_t linesSeen,linesKept,rotations,attachments;
static atomic_bool installed,createdOwn;
static NSHashTable *logs;          // SPTLog instances seen, weak
static id ownLog;                  // the SPTLog Pixie created when Spotify had none
static NSMutableDictionary<NSString *,NSNumber *> *modules;
static NSString *lastLineAt;
static atomic_bool creating;

static NSURL *directory(void) {return [NSFileManager.defaultManager URLsForDirectory:NSDocumentDirectory inDomains:NSUserDomainMask].firstObject;}
NSArray<NSURL *> *SAPCoreLogFiles(void) {
    return @[[directory() URLByAppendingPathComponent:@"PixieCoreLog.txt"],[directory() URLByAppendingPathComponent:@"PixieCoreLog.1.txt"]];
}
BOOL SAPCoreLogWanted(NSString *module,NSString *line) {
    NSString *text=[[NSString stringWithFormat:@"%@ %@",module?:@"",line?:@""] lowercaseString];
    for(NSString *word in @[@"offline",@"opc",@"playable",@"cache key",@"cached key",@"keycache",@"key cache",@"key-cache",@"keystore",
                            @"sync level",@"token status",@"device token",@"device_token",@"prune",@"curat",@"backup",@"locally"])
        if([text containsString:word])return YES;
    return NO;
}
// These lines end up in a debug log people paste in public: hide the account name, device ids, e-mails and tokens.
NSString *SAPCoreLogHidePrivate(NSString *line) {
    static NSArray<NSArray *> *rules;static NSRegularExpression *identifier;static dispatch_once_t once;
    dispatch_once(&once,^{
        NSRegularExpression *(^compile)(NSString *)=^(NSString *pattern){return [NSRegularExpression regularExpressionWithPattern:pattern options:NSRegularExpressionCaseInsensitive error:NULL];};
        rules=@[
            @[compile(@"(?<=/)[^/\\s]+-user(?=/|\\s|$)"),@"[hidden]-user"],
            @[compile(@"(spotify:user:|\\buser[ _]?name[\"']?\\s*[=:]\\s*[\"']?)[^\\s:,;\"'/]+"),@"$1[hidden]"],
            @[compile(@"(username has suspicious format:\\s*).+"),@"$1[hidden]"],
            @[compile(@"[\\w.+-]+@[\\w-]+(?:\\.[\\w-]+)*\\.[a-z]{2,}\\b"),@"[hidden]"],
            @[compile(@"\\bbearer\\s+[\\w.+/=~-]{16,}"),@"Bearer [hidden]"],
            @[compile(@"((?:token|key|secret|password|cookie|authorization)[\"']?\\s*[=:]\\s*[\"']?)[\\w.+/=~-]{16,}"),@"$1[hidden]"]];
        identifier=compile(@"\\b[0-9a-f]{8}-[0-9a-f-]{27}\\b|\\b[0-9a-f]{16,}\\b");
    });
    if(!line.length)return @"";
    NSMutableString *text=[line mutableCopy];
    for(NSArray *rule in rules)[rule[0] replaceMatchesInString:text options:0 range:NSMakeRange(0,text.length) withTemplate:rule[1]];
    // Track and file ids look the same, so long ids go only where the line talks about devices.
    if([text rangeOfString:@"device" options:NSCaseInsensitiveSearch].location!=NSNotFound)
        [identifier replaceMatchesInString:text options:0 range:NSMakeRange(0,text.length) withTemplate:@"[hidden]"];
    return text;
}
static NSString *stamp(NSDate *date) {
    static NSDateFormatter *format;static dispatch_once_t once;
    dispatch_once(&once,^{format=[NSDateFormatter new];format.locale=[NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];format.dateFormat=@"yyyy-MM-dd HH:mm:ss.SSS";});
    return [format stringFromDate:[date isKindOfClass:NSDate.class]?date:NSDate.date];
}
static void openFile(void) {
    NSURL *url=SAPCoreLogFiles()[0];
    if(![NSFileManager.defaultManager fileExistsAtPath:url.path])[NSData.data writeToURL:url atomically:NO];
    handle=[NSFileHandle fileHandleForWritingAtPath:url.path];
    fileBytes=[handle seekToEndOfFile];
}
static void append(NSString *text) {
#ifndef SAP_TESTING
    // Core lines are Eevee log lines now; there is no separate core log file.
    SAPLog(@"[Pixie][core] %@",[text stringByTrimmingCharactersInSet:NSCharacterSet.newlineCharacterSet]);
    return;
#endif
    if(!handle)openFile();
    if(!handle)return;
    NSData *data=[text dataUsingEncoding:NSUTF8StringEncoding];
    if(fileBytes+data.length>fileLimit) {
        [handle closeFile];handle=nil;
        NSArray<NSURL *> *files=SAPCoreLogFiles();
        [NSFileManager.defaultManager removeItemAtURL:files[1] error:NULL];
        [NSFileManager.defaultManager moveItemAtURL:files[0] toURL:files[1] error:NULL];
        atomic_fetch_add(&rotations,1);openFile();if(!handle)return;
    }
    [handle writeData:data];fileBytes+=data.length;
}
static void receive(NSString *module,NSString *line,NSString *file,long long number,NSDate *at,long long level) {
    if(!SAPDiagnosticsEnabled())return;
    uint64_t seen=atomic_fetch_add(&linesSeen,1);
    BOOL head=seen<unfilteredHead,wanted=SAPCoreLogWanted(module,line);
    dispatch_async(writer,^{
        NSString *key=module.length?module:@"-";
        if(modules.count<64||modules[key])modules[key]=@(modules[key].unsignedLongLongValue+1);
        if(!head&&!wanted)return;
        atomic_fetch_add(&linesKept,1);
        NSString *source=file.length?[NSString stringWithFormat:@" %@:%lld",file.lastPathComponent,number]:@"";
        lastLineAt=stamp(at);
        append([NSString stringWithFormat:@"%@ L%lld [%@]%@ %@%@\n",lastLineAt,level,key,source,SAPCoreLogHidePrivate(line),wanted?@"":@"  (launch head)"]);
    });
}

@interface SAPCoreLogObserver : NSObject
@end
@implementation SAPCoreLogObserver
// SPTLogObserver: lines from the C++ core.
- (void)log:(id)dispatcher wroteLine:(const char *)line fromModule:(const char *)module file:(const char *)file line:(long long)number
   threadId:(unsigned long long)thread at:(NSDate *)at logLevel:(int)level isBreadcrumb:(BOOL)breadcrumb {
    if(!line)return;
    receive(module?@(module):@"",[NSString stringWithUTF8String:line]?:@"",file?@(file):@"",number,at,level);
}
// SPTLogObserver: on device the core's lines arrive here, as UTF-8 bytes that may end with the C terminator
// (the same path Pixie's native error log reads).
- (void)logSwift:(id)log line:(NSData *)data module:(NSString *)module file:(NSString *)file line:(NSInteger)number threadId:(NSUInteger)thread
              at:(id)at logLevel:(int)level isBreadcrumb:(BOOL)breadcrumb {
    if(![data isKindOfClass:NSData.class]||!data.length)return;
    NSUInteger length=MIN(data.length,(NSUInteger)4096);const char *bytes=data.bytes;
    while(length&&bytes[length-1]=='\0')length--;
    NSString *line=[[NSString alloc]initWithBytes:bytes length:length encoding:NSUTF8StringEncoding];
    if(!line)return;
    receive([module isKindOfClass:NSString.class]?module:@"",line,[file isKindOfClass:NSString.class]?file:@"",number,at,level);
}
@end
static SAPCoreLogObserver *observer;

// Every SPTLog is remembered, so turning diagnostics on later attaches to it; Pixie listens only while they are on.
static void attach(id log) {
    if(!log)return;
    @synchronized(logs){if(![logs containsObject:log])[logs addObject:log];}
    SEL add=NSSelectorFromString(@"addObserver:");
    if(!SAPDiagnosticsEnabled()||![log respondsToSelector:add])return;
    ((void(*)(id,SEL,id))objc_msgSend)(log,add,observer);atomic_fetch_add(&attachments,1);
    SAP_TRACE("core_log","observer_attached",0,@{@"log":[NSString stringWithFormat:@"%p",log],@"attachments":@(atomic_load(&attachments))});
}
static void detachAll(void) {
    SEL remove=NSSelectorFromString(@"removeObserver:");NSArray *all;
    @synchronized(logs){all=logs.allObjects;}
    for(id log in all)if([log respondsToSelector:remove])((void(*)(id,SEL,id))objc_msgSend)(log,remove,observer);
}

void SAPInstallCoreLog(void) {
    static dispatch_once_t once;
    dispatch_once(&once,^{
        writer=dispatch_queue_create("SpotifyAudioProbe.core-log",DISPATCH_QUEUE_SERIAL);
        logs=[NSHashTable weakObjectsHashTable];modules=[NSMutableDictionary dictionary];
        observer=[SAPCoreLogObserver new];
        Protocol *protocol=objc_getProtocol("SPTLogObserver");
        if(protocol)class_addProtocol(SAPCoreLogObserver.class,protocol);
        Class cls=NSClassFromString(@"SPTLog");
        SEL init=NSSelectorFromString(@"initWithIdentifier:");
        Method method=cls?class_getInstanceMethod(cls,init):NULL;
        if(method) {
            id (*original)(id,SEL,id)=(void *)method_getImplementation(method);
            method_setImplementation(method,imp_implementationWithBlock(^id(id self,id identifier){
                id log=original(self,init,identifier);
                SAP_TRACE("core_log","spotify_log_created",0,@{@"log":[NSString stringWithFormat:@"%p",log],@"identifier":[identifier description]?:@"",@"while_creating_own":@(atomic_load(&creating))});
                // Pixie's own SPTLogs (SAP...) carry the same core lines again; listen to Spotify's only.
                BOOL pixieOwn=[identifier isKindOfClass:NSString.class]&&[identifier hasPrefix:@"SAP"];
                if(!atomic_load(&creating)&&!pixieOwn)attach(log);else if(!pixieOwn)@synchronized(logs){if(log)[logs addObject:log];}
                return log;
            }));
            atomic_store(&installed,true);
        }
        [NSNotificationCenter.defaultCenter addObserverForName:SAPDiagnosticsDidChangeNotification object:nil queue:nil usingBlock:^(NSNotification *note){
            if(!SAPDiagnosticsEnabled()){detachAll();return;}
            NSArray *all;@synchronized(logs){all=logs.allObjects;}
            for(id log in all)attach(log);
            SAPCoreLogEnsureLog();
        }];
        SAP_TRACE("core_log","installed",0,@{@"init_hooked":@(atomic_load(&installed)),@"protocol_found":@(protocol!=nil)});
        // Spotify creates its log during launch; if it has not by then, install one.
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(5*NSEC_PER_SEC)),dispatch_get_main_queue(),^{SAPCoreLogEnsureLog();});
    });
}
void SAPCoreLogEnsureLog(void) {
    if(!SAPDiagnosticsEnabled())return;
    NSUInteger count;@synchronized(logs){count=logs.allObjects.count;}
    Class cls=NSClassFromString(@"SPTLog");
    SEL create=NSSelectorFromString(@"createAndInstallLogWithObserver:identificator:");
    SAP_TRACE("core_log","ensure",0,@{@"logs_seen":@(count),@"own_log":@(ownLog!=nil),@"class_found":@(cls!=nil),@"can_create":@([cls respondsToSelector:create])});
    // A report half a minute later shows whether any line arrived.
    static dispatch_once_t later;
    dispatch_once(&later,^{dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(30*NSEC_PER_SEC)),dispatch_get_main_queue(),^{SAP_TRACE("core_log","report_after_launch",0,SAPCoreLogReport());});});
    if(count||ownLog)return;
    if(![cls respondsToSelector:create])return;
    atomic_store(&creating,true);
    ownLog=((id(*)(id,SEL,id,id))objc_msgSend)(cls,create,observer,@"PixieCoreLog");
    atomic_store(&creating,false);
    if(ownLog){atomic_store(&createdOwn,true);@synchronized(logs){[logs addObject:ownLog];}atomic_fetch_add(&attachments,1);}
    SAP_TRACE("core_log","own_log_created",0,@{@"created":@(ownLog!=nil)});
}
NSDictionary *SAPCoreLogReport(void) {
    __block NSDictionary *counts;__block NSString *last;__block unsigned long long bytes;
    if(writer)dispatch_sync(writer,^{counts=[modules copy];last=lastLineAt;bytes=fileBytes;});
    NSUInteger count;@synchronized(logs){count=logs.allObjects.count;}
    return @{@"init_hooked":@(atomic_load(&installed)),@"logs_seen":@(count),@"created_own_log":@(atomic_load(&createdOwn)),
             @"observer_attachments":@(atomic_load(&attachments)),@"lines_seen":@(atomic_load(&linesSeen)),@"lines_kept":@(atomic_load(&linesKept)),
             @"rotations":@(atomic_load(&rotations)),@"bytes_in_current_file":@(bytes),@"last_line_at":last?:NSNull.null,@"modules":counts?:@{}};
}
#ifdef SAP_TESTING
void SAPCoreLogTestSetLimit(unsigned long long bytes) {fileLimit=bytes;}
void SAPCoreLogTestDrain(void) {if(writer)dispatch_sync(writer,^{[handle synchronizeFile];});}
#endif
