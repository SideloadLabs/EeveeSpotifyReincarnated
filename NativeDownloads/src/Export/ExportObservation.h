#pragma once
#import <Foundation/Foundation.h>
NSDictionary *SAPExportObservationReport(void);
// YES when the running Spotify carries Pixie's export observation points (a build with a matching target
// profile). Elsewhere export is unavailable; downloads do not depend on it.
BOOL SAPExportAvailable(void);
