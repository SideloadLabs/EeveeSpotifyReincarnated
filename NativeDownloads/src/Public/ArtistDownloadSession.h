#pragma once
#import <Foundation/Foundation.h>
// All entry points and snapshots are on main. Detaching cancels UI state reads owned by the UI. Pending work
// keeps native completion observations through bounded read-only stream repair.
@interface SAPArtistSessionObservation : NSObject
- (void)extendReleases:(NSArray<NSDictionary *> *)releases;
- (void)refresh;
- (void)invalidate;
@end
SAPArtistSessionObservation *SAPObserveArtistSession(NSArray<NSDictionary *> *releases,void (^completion)(NSDictionary *));
dispatch_block_t SAPObserveArtistDownloadSession(NSArray<NSDictionary *> *catalogReleases,void (^completion)(NSDictionary *snapshot));
SAPArtistSessionObservation *SAPObserveArtistSessionForArtist(NSString *artistURI,NSArray<NSDictionary *> *releases,void (^completion)(NSDictionary *));
void SAPCancelArtistDownloadSession(NSString *artistURI);
// Cancel one task lease. YES means its exclusive native Stop is still pending.
BOOL SAPCancelArtistDownloadOwner(NSString *artistURI,NSString *ownerToken);
BOOL SAPContinueArtistDownloads(NSString *artistURI,NSArray<NSDictionary *> *releases,NSString **error);
void SAPClosePlaylistDownloadFeed(NSString *playlistURI);
void SAPForgetPlaylistDownloadIntent(NSString *playlistURI);
// Reserve a complete task batch in FIFO order without native reads or mutations. Append activates each
// matching task lease in place after its metadata is ready.
BOOL SAPReserveArtistDownloadSessionReleases(NSArray<NSDictionary *> *releases,NSString **error);
BOOL SAPAppendArtistDownloadSessionReleases(NSArray<NSDictionary *> *releases,NSString **error);
BOOL SAPContinueArtistDownloadSessionReleases(NSArray<NSDictionary *> *releases,NSString **error);
void SAPStopArtistDownloadSessionRelease(NSString *albumURI);
void SAPStopArtistDownloadSessionReleases(NSArray<NSDictionary *> *catalogReleases);
void SAPStopArtistDownloadSessionReleasesForArtist(NSString *artistURI,NSArray<NSDictionary *> *catalogReleases);
void SAPStopArtistDownloadSession(void);
