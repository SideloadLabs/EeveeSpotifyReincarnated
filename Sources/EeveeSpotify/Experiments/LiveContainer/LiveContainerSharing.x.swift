import Orion
import UIKit
import UniformTypeIdentifiers

private enum LiveContainerRedirect {
    // canOpenURL only answers for schemes listed in LSApplicationQueriesSchemes; for any other scheme it is
    // always false, even with the app installed (Instagram's direct and notes schemes, for one).
    static let declaredSchemes: Set<String> = Set(
        (Bundle.main.object(forInfoDictionaryKey: "LSApplicationQueriesSchemes") as? [String] ?? []).map { $0.lowercased() }
    )

    static func open(_ url: URL, completionHandler: (@MainActor (ObjCBool) -> Void)?) {
        UIPasteboard.general.addItems([[UTType.url.identifier: url]])

        let data = url.dataRepresentation
        let liveContainerUrl = URL(string: "livecontainer://open-url?url=\(data.base64EncodedString())")!

        UIApplication.shared.open(liveContainerUrl, options: [:]) { success in
            completionHandler?(true)

            if !success {
                PopUpHelper.showPopUp(
                    delayed: false,
                    message: "could_not_share_popup".localized,
                    buttonText: "OK".uiKitLocalized
                )
            }
        }
    }
}

class UIApplicationLiveContainerSharingHook: ClassHook<UIApplication> {
    func openURL(
        _ url: URL,
        options: [String: Any],
        completionHandler: (@MainActor (ObjCBool) -> Void)?
    ) {
        guard UserDefaults.experimentsOptions.liveContainerSharing,
              let scheme = url.scheme?.lowercased(),
              // A web link that no app takes is a normal answer for Spotify, not a failed share.
              !["livecontainer", "http", "https"].contains(scheme) else {
            orig.openURL(url, options: options, completionHandler: completionHandler)
            return
        }

        if LiveContainerRedirect.declaredSchemes.contains(scheme) {
            if target.canOpenURL(url) {
                orig.openURL(url, options: options, completionHandler: completionHandler)
            } else {
                LiveContainerRedirect.open(url, completionHandler: completionHandler)
            }
            return
        }

        orig.openURL(url, options: options, completionHandler: { success in
            if success.boolValue {
                completionHandler?(success)
            } else {
                LiveContainerRedirect.open(url, completionHandler: completionHandler)
            }
        })
    }
}
