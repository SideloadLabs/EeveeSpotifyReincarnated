import Foundation
import Orion

// PixieAuthentication needs Spotify's own request headers for the offline device manager.
struct PixieAuthenticationCaptureGroup: HookGroup { }

class PixieDataLoaderServiceCaptureHook: ClassHook<NSObject> {
    typealias Group = PixieAuthenticationCaptureGroup
    static let targetName = "SPTDataLoaderService"

    func URLSession(
        _ session: URLSession,
        task: URLSessionDataTask,
        didCompleteWithError error: Error?
    ) {
        PixieAuthentication.capture(task.currentRequest, session: session)
        orig.URLSession(session, task: task, didCompleteWithError: error)
    }
}

class PixieHttpClientCaptureHook: ClassHook<NSObject> {
    typealias Group = PixieAuthenticationCaptureGroup
    static let targetName = "Connectivity_HttpClientKit.HttpClientURLSession"

    func URLSession(
        _ session: URLSession,
        task: URLSessionDataTask,
        didCompleteWithError error: Error?
    ) {
        PixieAuthentication.capture(task.currentRequest, session: session)
        orig.URLSession(session, task: task, didCompleteWithError: error)
    }
}

func activatePixieAuthenticationCapture() {
    // The Premium bootstrap hooks already call the capture when they are active.
    guard !(EeveeSpotify.hookTarget == .v91 && UserDefaults.patchType.isPatching) else { return }
    PixieAuthenticationCaptureGroup().activate()
    writeDebugLog("[INIT] Activated PixieAuthenticationCaptureGroup")
}
