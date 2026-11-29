import Foundation

class OfflineHelper {
    static private let applicationSupportDirectory = FileManager.default.urls(
        for: .applicationSupportDirectory, in: .userDomainMask
    )
    .first!
    
    //
    
    static private let persistentCachePath = applicationSupportDirectory
        .appendingPathComponent("PersistentCache")
    
    static private let remoteConfigPath = applicationSupportDirectory
        .appendingPathComponent("remote-config")
    
    //
    
    static func resetData() {
        for target in [persistentCachePath, remoteConfigPath] {
            do {
                try FileManager.default.removeItem(at: target)
            } catch CocoaError.fileNoSuchFile {
                continue
            } catch {
                NSLog("[OfflineHelper] Failed to remove %@: %@", target.path, error as NSError)
            }
        }
    }
}
