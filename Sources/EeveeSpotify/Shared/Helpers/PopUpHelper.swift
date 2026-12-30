import UIKit
import Orion

struct PopUpHelper {
    private static var isPopUpShowing = false
    
    private static var lastPresentedAt: TimeInterval = 0

    static let sharedPresenter = type(
        of: Dynamic.SPTEncorePopUpPresenter
        .alloc(interface: SPTEncorePopUpPresenter.self)
    )
    .shared()

    static func showPopUp(
        delayed: Bool = false,
        message: String,
        buttonText: String,
        secondButtonText: String? = nil,
        onPrimaryClick: (() -> Void)? = nil,
        onSecondaryClick: (() -> Void)? = nil
    ) {
        DispatchQueue.main.asyncAfter(deadline: delayed ? .now() + 3.0 : .now()) {
            let now = CACurrentMediaTime()
            if isPopUpShowing && (now - lastPresentedAt) < 15.0 {
                return
            }

            let model = Dynamic.SPTEncorePopUpDialogModel
                .alloc(interface: SPTEncorePopUpDialogModel.self)
                .initWithTitle(
                    "EeveeSpotify",
                    description: message,
                    image: nil,
                    primaryButtonTitle: buttonText,
                    secondaryButtonTitle: secondButtonText
                )

            let dialog = Dynamic.SPTEncorePopUpDialog
                .alloc(interface: SPTEncorePopUpDialog.self)
                .`init`()
            
            dialog.update(model)
            dialog.setEventHandler({ state in
                switch (state) {
                
                case .primary: onPrimaryClick?()
                case .secondary: onSecondaryClick?()

                }

                sharedPresenter.dismissPopupWithAnimate(true, clearQueue: false, completion: nil)
                isPopUpShowing = false
            })

            isPopUpShowing = true
            lastPresentedAt = now
            sharedPresenter.presentPopUp(dialog)
        }
    }
}
