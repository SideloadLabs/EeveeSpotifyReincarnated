#pragma once
#import <Foundation/Foundation.h>
// Spotify's Offline Backup (the core's "offline playable cache").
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
// Pure: Offline access from GetOfflinePlaybackStatus { allowed = 1, explicitly_enabled = 2,
// implicitly_enabled = 3 }: the switch Spotify's settings show is explicitly_enabled.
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
// Called once at launch: follows Offline access and opens the backup page's entry points while it is on.
void SAPInstallOfflineBackup(void);
// Makes the backup page's entry points answer yes while Offline access is on; NO until Spotify's classes exist.
BOOL SAPOfflineBackupHookEntry(void);
