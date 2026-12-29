#pragma once
#import <Foundation/Foundation.h>

// Spotify's own "Clear cache" (Settings > Storage): one Storage.DeleteUnlockedItems request with the empty
// DeleteUnlockedItemsParams, exactly the call Spotify sends from its Settings button.
void SAPClearSpotifyCache(void (^completion)(NSDictionary *result,NSString *error));
