#import <Foundation/Foundation.h>
#import "CoreLog.h"
#import "Diagnostics.h"
#import <objc/message.h>
#include <assert.h>
#include <stdlib.h>
#include <string.h>

// A stand-in for Spotify's SPTLog dispatcher: observers get each core line through
// log:wroteLine:fromModule:file:line:threadId:at:logLevel:isBreadcrumb:.
@protocol SPTLogObserver <NSObject>
- (void)log:(id)dispatcher wroteLine:(const char *)line fromModule:(const char *)module file:(const char *)file line:(long long)number
   threadId:(unsigned long long)thread at:(NSDate *)at logLevel:(int)level isBreadcrumb:(BOOL)breadcrumb;
@end
static NSMutableArray *created;
@interface SPTLog : NSObject
@property(nonatomic,strong) NSHashTable *observers;
@property(nonatomic) BOOL hasObservers, installed;
@end
@implementation SPTLog
- (instancetype)initWithIdentifier:(id)identifier {if((self=[super init]))self.observers=[NSHashTable weakObjectsHashTable];[created addObject:self];return self;}
- (void)addObserver:(id)observer {[self.observers addObject:observer];self.hasObservers=self.observers.count>0;}
- (void)removeObserver:(id)observer {[self.observers removeObject:observer];self.hasObservers=self.observers.count>0;}
- (void)install {self.installed=YES;}
+ (instancetype)createAndInstallLogWithObserver:(id)observer identificator:(id)identifier {
    SPTLog *log=[[SPTLog alloc]initWithIdentifier:identifier];[log addObserver:observer];[log install];return log;
}
- (void)emit:(const char *)line module:(const char *)module {
    if(!self.hasObservers)return;   // the core only sends lines while someone listens
    for(id<SPTLogObserver> o in self.observers.allObjects)
        [o log:self wroteLine:line fromModule:module file:"offline/offline_manager.cpp" line:42 threadId:7 at:NSDate.date logLevel:3 isBreadcrumb:NO];
}
// On device the core's lines come through the Swift path: bytes with the C terminator, NSString module and file.
- (void)emitSwift:(const char *)line module:(NSString *)module {
    if(!self.hasObservers)return;
    NSData *data=[NSData dataWithBytes:line length:strlen(line)+1];
    for(id o in self.observers.allObjects)
        ((void(*)(id,SEL,id,id,id,id,NSInteger,NSUInteger,id,int,BOOL))objc_msgSend)(o,NSSelectorFromString(@"logSwift:line:module:file:line:threadId:at:logLevel:isBreadcrumb:"),
            self,data,module,@"offline/offline_manager.cpp",43,8,NSDate.date,4,NO);
}
@end

static NSString *readAll(void) {
    NSMutableString *text=[NSMutableString string];
    for(NSURL *url in SAPCoreLogFiles().reverseObjectEnumerator){NSString *part=[NSString stringWithContentsOfURL:url encoding:NSUTF8StringEncoding error:NULL];if(part)[text appendString:part];}
    return text;
}

int main(int argc,char **argv) {@autoreleasepool{
    BOOL own=argc>1&&!strcmp(argv[1],"own");
    // Keep the log out of the real Documents folder.
    NSString *home=[NSTemporaryDirectory() stringByAppendingPathComponent:[NSUUID UUID].UUIDString];
    [NSFileManager.defaultManager createDirectoryAtPath:[home stringByAppendingPathComponent:@"Documents"] withIntermediateDirectories:YES attributes:nil error:NULL];
    setenv("CFFIXED_USER_HOME",home.fileSystemRepresentation,1);
    assert([SAPCoreLogFiles()[0].path hasPrefix:home]);
    created=[NSMutableArray array];(void)@protocol(SPTLogObserver);
    if(own) {
        // No SPTLog from Spotify: Pixie creates and installs its own so the core still reports.
        SAPDiagnosticsSetEnabled(NO);SAPInstallCoreLog();SAPCoreLogEnsureLog();
        assert(created.count==0);                       // diagnostics off: nothing is created
        SAPDiagnosticsSetEnabled(YES);                  // turning them on runs the ensure step
        assert(created.count==1&&[created[0] installed]&&[created[0] hasObservers]&&[SAPCoreLogReport()[@"created_own_log"]boolValue]);
        SAPCoreLogEnsureLog();assert(created.count==1); // only once
        [created[0] emit:"OPC: 3 tracks found" module:"offline"];SAPCoreLogTestDrain();
        assert([readAll() containsString:@"OPC: 3 tracks found"]);
        // Rotation keeps one previous file.
        SAPCoreLogTestSetLimit(600);
        for(int i=0;i<40;i++)[created[0] emit:"OPC: rotation test line" module:"offline"];
        SAPCoreLogTestDrain();
        assert([SAPCoreLogReport()[@"rotations"]unsignedLongLongValue]>0);
        assert([NSFileManager.defaultManager fileExistsAtPath:SAPCoreLogFiles()[1].path]);
        unsigned long long size=[[NSFileManager.defaultManager attributesOfItemAtPath:SAPCoreLogFiles()[0].path error:NULL]fileSize];
        assert(size<=600);
        SAPDiagnosticsSetEnabled(NO);[NSFileManager.defaultManager removeItemAtPath:home error:NULL];
        puts("PASS without Spotify's log Pixie installs its own once; rotation keeps the file under the limit and one previous file");
        return 0;
    }

    // The filter keeps offline, Offline Backup (OPC) and key-cache lines and nothing else.
    assert(SAPCoreLogWanted(@"offline",@"sync level updated"));
    assert(SAPCoreLogWanted(@"core",@"cache key timeout fired while offline: cached keys unusable"));
    assert(SAPCoreLogWanted(@"",@"OPC: 12 tracks found in a total of 1 batches"));
    assert(SAPCoreLogWanted(@"",@"isLocallyPlayable spotify:track:1: false"));
    assert(SAPCoreLogWanted(@"",@"Token status changed! Want token: 1"));
    assert(!SAPCoreLogWanted(@"connect",@"cluster update after backend connection"));
    assert(!SAPCoreLogWanted(@"",@"auth token refreshed"));
    puts("PASS filter keeps offline, Offline Backup and key-cache lines");

    // What identifies the account or the device is hidden, the rest of the line stays.
    NSDictionary<NSString *,NSString *> *hidden=@{
        @"LevelDB directory /var/Library/PersistentCache/Users/some.name-user/primary.ldb size: 68 bytes":@"LevelDB directory /var/Library/PersistentCache/Users/[hidden]-user/primary.ldb size: 68 bytes",
        @"cluster changed: changed devices = 0123456789abcdef0123456789abcdef01234567":@"cluster changed: changed devices = [hidden]",
        @"loading spotify:user:somebody:playlist:1":@"loading spotify:user:[hidden]:playlist:1",
        @"credentials username: somebody, retry 1":@"credentials username: [hidden], retry 1",
        @"credentials username has suspicious format: some body":@"credentials username has suspicious format: [hidden]",
        @"account some.name@example.com logged in":@"account [hidden] logged in",
        @"sent Authorization: Bearer abcdefghijklmnop.qrst":@"sent Authorization: Bearer [hidden]",
        @"device token=abcdefghijklmnopqrst status 2":@"device token=[hidden] status 2"};
    for(NSString *line in hidden)assert([SAPCoreLogHidePrivate(line) isEqualToString:hidden[line]]);
    for(NSString *line in @[@"Token status changed! Want token: 1",@"Clip@0x10ab started at 5 (120ms)",
                            @"key prefetched for track: spotify:track:1 (file: 0123456789abcdef0123456789abcdef01234567)",
                            @"cache key timeout scheduled in 1800 seconds"])
        assert([SAPCoreLogHidePrivate(line) isEqualToString:line]);
    assert([SAPCoreLogHidePrivate(nil) isEqualToString:@""]);
    puts("PASS account name, device ids, e-mails and tokens are hidden");

    SAPDiagnosticsSetEnabled(NO);
    SAPInstallCoreLog();
    // With diagnostics off Pixie does not listen, so the core is not asked for lines.
    SPTLog *quiet=[[SPTLog alloc]initWithIdentifier:@"spotify"];
    assert(!quiet.hasObservers);
    SAPCoreLogEnsureLog();assert(created.count==1);
    // Turning diagnostics on attaches to the existing log; Spotify's own log means no second one.
    SAPDiagnosticsSetEnabled(YES);
    assert(quiet.hasObservers);
    SAPCoreLogEnsureLog();assert(created.count==1&&![SAPCoreLogReport()[@"created_own_log"]boolValue]);
    // Pixie's own SPTLogs (SAP...) repeat the same core lines, so Pixie does not listen to them.
    SPTLog *pixieOwn=[[SPTLog alloc]initWithIdentifier:@"SAPNativeOfflineErrors"];
    assert(!pixieOwn.hasObservers);
    // A log Spotify creates while diagnostics are on is attached at once.
    SPTLog *log=[[SPTLog alloc]initWithIdentifier:@"spotify2"];
    assert(log.hasObservers);
    for(int i=0;i<205;i++)[log emit:"unrelated startup line" module:"core"];
    [log emit:"went offline: cache key timeout scheduled in 1800 seconds" module:"offline"];
    [log emit:"offline cache of spotify:user:somebody" module:"offline"];
    [log emit:"connect cluster changed" module:"connect"];
    [log emitSwift:"cache key timeout fired while offline: cached keys unusable (opc_allowed: 0)" module:@"offline"];
    [log emitSwift:"connect volume" module:@"connect"];
    SAPCoreLogTestDrain();
    NSString *text=readAll();
    assert([text containsString:@"[offline] offline_manager.cpp:42 went offline: cache key timeout scheduled in 1800 seconds"]);
    assert([text containsString:@"(launch head)"]&&![text containsString:@"connect cluster changed"]&&![text containsString:@"connect volume"]);
    assert([text containsString:@"L4 [offline] offline_manager.cpp:43 cache key timeout fired while offline: cached keys unusable (opc_allowed: 0)\n"]);
    assert([text containsString:@"offline cache of spotify:user:[hidden]\n"]&&![text containsString:@"somebody"]);
    NSDictionary *report=SAPCoreLogReport();
    assert([report[@"lines_seen"]unsignedLongLongValue]==210&&[report[@"lines_kept"]unsignedLongLongValue]==203);
    assert([report[@"modules"][@"core"]intValue]==205&&[report[@"modules"][@"connect"]intValue]==2&&[report[@"init_hooked"]boolValue]);
    puts("PASS observer attaches to Spotify's logs, keeps the launch head and wanted lines, counts modules");

    // Diagnostics off: Pixie stops listening, nothing more is written.
    SAPDiagnosticsSetEnabled(NO);
    assert(!log.hasObservers&&!quiet.hasObservers);
    [log emit:"offline: sync level updated" module:"offline"];SAPCoreLogTestDrain();
    assert(![readAll() containsString:@"sync level updated"]);
    puts("PASS diagnostics off detaches and writes nothing");

    SAPDiagnosticsSetEnabled(NO);
    [NSFileManager.defaultManager removeItemAtPath:home error:NULL];
    return 0;
}}
