#pragma once
#import <Foundation/Foundation.h>

void SAPInstallNativeOffline(void);
NSDictionary *SAPKeyRequestModeReport(void);
// The offline restriction setter found by code shape this launch, or 0.
uintptr_t SAPRestrictionSetterAddress(void);
void SAPReadNativeOfflineQuota(void (^completion)(NSDictionary *));
void SAPPrepareNativeOffline(BOOL (^stillRequested)(void), void (^completion)(BOOL, NSString *));
BOOL SAPSubmitNativeAlbumDownload(NSString *albumURI,NSArray<NSString *> *trackURIs,NSString **reason);
// User-confirmed export refresh only. Return means invocation, not completion.
BOOL SAPResetNativeEntityDownload(NSString *uri,NSString **reason);
NSDictionary *SAPNativeOfflineReport(void);
void SAPSampleNativeOffline(void);
void SAPReadNativeTrackState(NSString *uri);
