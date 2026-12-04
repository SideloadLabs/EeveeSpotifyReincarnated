import Orion
import UIKit

struct InstgramDestinationGroup: HookGroup { }

// Spotify 9.2 dropped SPTSharingSDK and SPTShare_FoundationImplProperties; the Instagram
// destinations are now plain remote flags read by the Swift sharing SDK.
enum InstagramShareFlags {
    static let all: [String: Any] = [
        "ios-feature-share.is_instagram_direct_message_sharing_enabled": true,
        "ios-feature-share-menu.is_instagram_stories_canvas_sharing_enabled": true,
        "ios-share-destinationhandler-impl.is_instagram_notes_enabled": true,
    ]
}

class SPTSharingSDKHook: ClassHook<NSObject> {
    typealias Group = InstgramDestinationGroup
    static let targetName = "SPTSharingSDK"
    
    func canHandleShareDestination(_ destination: SPTSharingSDKDestination) -> Bool {
        if destination.destinationID().contains("instagram") {
            return true
        }
        
        return orig.canHandleShareDestination(destination)
    }
}

class FoundationImplPropertiesHook: ClassHook<NSObject> {
    typealias Group = InstgramDestinationGroup
    static let targetName = "SPTShare_FoundationImplProperties"
    
    func isInstagramStoriesCanvasSharingEnabled() -> Bool { return true }
    func isInstagramDirectMessageSharingEnabled() -> Bool { return true }
}
