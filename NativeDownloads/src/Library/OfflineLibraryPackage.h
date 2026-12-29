#pragma once
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN
// Prepared M4A/Ogg files in app temporary storage or Documents/Pixie Exports. Required: file (file NSURL),
// uri (track identity).
FOUNDATION_EXPORT NSProgress *SAPPrepareOfflineLibraryPackage(
    NSArray<NSDictionary *> *tracks, BOOL zip,
    void (^ _Nullable progress)(double fraction),
    void (^completion)(NSURL * _Nullable package, NSError * _Nullable error));
FOUNDATION_EXPORT void SAPReleaseOfflineLibraryPackage(NSURL *package);
NS_ASSUME_NONNULL_END
