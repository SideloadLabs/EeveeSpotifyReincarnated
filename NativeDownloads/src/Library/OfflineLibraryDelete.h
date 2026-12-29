#pragma once
#import <Foundation/Foundation.h>

// Call only after the app's confirmation. Removes native policies and saved flags only for this exact
// selection. Never deletes Spotify files directly. Returns before any main-queue callback.
extern NSString *const SAPOfflineLibraryDeleteBusyError;
NSProgress *SAPDeleteOfflineLibrarySelection(NSArray<NSDictionary *> *rows,
    void (^event)(NSDictionary *event),
    void (^completion)(NSArray<NSDictionary *> *results,NSString *error));
