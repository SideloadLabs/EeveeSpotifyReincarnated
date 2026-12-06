#pragma once
#import <Foundation/Foundation.h>
// Spotify's Offline Backup (the core's "offline playable cache"). With Pixie, Eevee turns the core's backup on and
// always shows Settings → Offline access; whether it is used is that switch, which Pixie reads and changes through
// the same core command, at once and without a relaunch. Only service, method and class names are used, never
// addresses. Spotify builds the backup page's track list at launch, so tracks cached later show after a relaunch.
extern NSString *const SAPOfflineBackupService;
// Posted on the main queue when Offline access changes, from Spotify's settings or from Pixie.
extern NSString *const SAPOfflineAccessDidChangeNotification;
// GetTracksRequest { query { sort_by = ADD_TIME_DESC, range { length } }, policy { track, add_time, artist } }.
NSData *SAPOfflineBackupTracksRequest(NSUInteger length);
// Pure: the backup's track count from a GetTracks reply, or -1 when the reply is missing, unreadable or refused.
NSInteger SAPOfflineBackupTrackCount(NSData *reply);
// Reads the count (read-only, one call) and reports it on the main queue; -1 when Spotify did not answer.
void SAPOfflineBackupRefreshCount(void (^completion)(NSInteger count));
// The last count read this launch, -1 before the first one.
NSInteger SAPOfflineBackupLastCount(void);
// Pure: Offline access from GetOfflinePlaybackStatus { allowed = 1, explicitly_enabled = 2, implicitly_enabled = 3 }:
// the switch Spotify's settings show is explicitly_enabled (allowed is also on implicitly while downloads exist).
// 1 on, 0 off, -1 unreadable.
NSInteger SAPOfflineAccessState(NSData *status);
// Follows Spotify's Offline access switch through its own status stream (SubscribeOfflinePlaybackStatus), as
// Spotify's settings do; started at launch.
void SAPOfflineAccessObserve(void);
// The last state seen: live once the stream answers, the last launch's before that, -1 when never seen.
NSInteger SAPOfflineAccessLastState(void);
// Sets Offline access as Spotify's own switch does (SetOfflinePlaybackAllowed). Turning it off removes every
// download, as Spotify warns. Reports whether Spotify accepted it, on the main queue.
void SAPOfflineAccessSet(BOOL enabled,void (^completion)(BOOL accepted,NSString *error));
// Pure: whether a SetAddedToYourLibrary reply reports success (status code 200, or none).
BOOL SAPOfflineBackupLibraryAccepted(NSData *reply);
// Pure: whether this Spotify version keeps the Offline Backup row's Your Library state in the core (9.2.4 and later).
BOOL SAPOfflineBackupLibraryInCore(NSString *version);
// Called once at launch: follows Offline access and opens the backup page's entry points while it is on.
void SAPInstallOfflineBackup(void);
// Makes the backup page's entry points answer yes while Offline access is on; NO until Spotify's classes exist.
BOOL SAPOfflineBackupHookEntry(void);
