#pragma once
#import <Foundation/Foundation.h>
// Spotify's core (C++) log, read through its SPTLog dispatcher: Pixie adds itself as an SPTLogObserver, which
// makes SPTLog ask the core for lines, and keeps the lines about offline playback, the offline playable cache
// (Offline Backup) and cached keys as [Pixie][core] lines in Eevee's debug log (host tests: PixieCoreLog.txt).
// Only while Eevee's Debug logging is on. Uses Objective-C class and selector names only, never addresses.
void SAPInstallCoreLog(void);
// If Spotify has not created an SPTLog (checked 5 s after install and when diagnostics turn on), install one.
void SAPCoreLogEnsureLog(void);
// Pure: whether a core line is kept.
BOOL SAPCoreLogWanted(NSString *module,NSString *line);
NSDictionary *SAPCoreLogReport(void);
NSArray<NSURL *> *SAPCoreLogFiles(void);
#ifdef SAP_TESTING
void SAPCoreLogTestSetLimit(unsigned long long bytes);
void SAPCoreLogTestDrain(void);
#endif
