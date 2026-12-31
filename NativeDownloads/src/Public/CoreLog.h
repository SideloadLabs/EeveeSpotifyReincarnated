#pragma once
#import <Foundation/Foundation.h>
// Spotify's core (C++) log, read through its SPTLog dispatcher: Pixie adds itself as an SPTLogObserver, which
// makes SPTLog ask the core for lines, and keeps the lines about offline playback.
void SAPInstallCoreLog(void);
// If Spotify has not created an SPTLog (checked 5 s after install and when diagnostics turn on), install one.
void SAPCoreLogEnsureLog(void);
// Pure: whether a core line is kept.
BOOL SAPCoreLogWanted(NSString *module,NSString *line);
// The line without the account name, device ids, e-mails and tokens.
NSString *SAPCoreLogHidePrivate(NSString *line);
NSDictionary *SAPCoreLogReport(void);
NSArray<NSURL *> *SAPCoreLogFiles(void);
#ifdef SAP_TESTING
void SAPCoreLogTestSetLimit(unsigned long long bytes);
void SAPCoreLogTestDrain(void);
#endif
