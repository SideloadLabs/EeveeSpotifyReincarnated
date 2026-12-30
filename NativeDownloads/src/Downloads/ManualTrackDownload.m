#import "Localization.h"
#import "TrackDownload.h"
#import "NativeOffline.h"
#import "TrackJournal.h"
#import "Diagnostics.h"
#import "SpotifyTransport.h"

// Pixie's access to Spotify's in-process transport: installs the transport hooks and reports what they see.
static NSArray *installed;
void SAPInstallTrackDownloader(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        SAPInitializeTransportRuntime();
        installed=SAPInstallSpotifyTransportHooks();
    });
}
void SAPVerifyCurrentTrack(void (^message)(NSString *)) {
    id value=SAPTransportObject(SAPTransportObject(SAPTransportObject(SAPTransportPlayer(),@"state"),@"track"),@"URI");
    NSString *uri=[value isKindOfClass:NSURL.class]?[value absoluteString]:[value isKindOfClass:NSString.class]?value:nil;
    if(![uri hasPrefix:@"spotify:track:"]) {SAP_JOURNAL_ACTION(@"verify_track_rejected",@{@"reason":@"current_track_uri_unavailable"});if(message)message(SAPLocalized(@"the_current_music_track_is_not"));return;}
    SAP_JOURNAL_ACTION(@"verify_track_requested",@{@"track_uri":uri});
    if(SAPDiagnosticsEnabled())SAPReadNativeTrackState(uri);
    SAPJournalVerifyTrack(uri,^(NSDictionary *track){
        SAP_JOURNAL_ACTION(@"verify_track_result",@{@"track_uri":uri,@"state":track[@"state"]?:@"unseen",
            @"state_code":track[@"state_code"]?:NSNull.null,@"progress":track[@"progress"]?:NSNull.null});
        if(!message)return;
        if(!track || [track[@"state"] isEqual:@"unseen"]) {
            message(SAPDiagnosticsEnabled()?SAPLocalized(@"the_core_did_not_confirm_this"):SAPLocalized(@"the_core_did_not_confirm_this_track"));return;
        }
        if(!SAPDiagnosticsEnabled()) {
            message([NSString stringWithFormat:SAPLocalized(@"core_progress"),uri,track[@"state"],track[@"state_code"],track[@"progress"]?:@0]);return;
        }
        message([NSString stringWithFormat:SAPLocalized(@"core_row_icon_observation_data_and"),uri,track[@"state"],track[@"state_code"],
            track[@"legacy_state"]?:SAPLocalized(@"not_received"),track[@"ui_status"]?:SAPLocalized(@"not_observed_2")]);
    });
}
NSDictionary *SAPTrackDownloadReport(void) {return SAPTrackDownloadReportWithJournal(nil);}
NSDictionary *SAPTrackDownloadReportWithJournal(NSDictionary *journalReport) {
    NSMutableDictionary *report = [NSMutableDictionary dictionary];
    report[@"installed_hooks"] = installed ?: @[];
    report[@"native_offline"] = SAPNativeOfflineReport();
    report[@"player_available"] = @(SAPTransportPlayer() != nil); report[@"transport_available"] = @(SAPCurrentTransport() != nil);
    report[@"journal_summary"] = (journalReport?SAPJournalSummaryForReport(journalReport):SAPJournalSummaryText()) ?: @"";
    [report addEntriesFromDictionary:SAPTransportWatchReport()];
    return report;
}
