import SwiftUI
import UIKit 

class EeveeSettingsViewController: SPTPageViewController {
    let settingsView: AnyView
    private var hasShownSpecialLicense = false
    private var appearanceObserver: NSObjectProtocol?
    
    init(_ frame: CGRect, settingsView: AnyView, navigationTitle: String) {
        self.settingsView = settingsView
        super.init(nibName: nil, bundle: nil)
        
        title = navigationTitle
    }

    deinit {
        if let appearanceObserver { NotificationCenter.default.removeObserver(appearanceObserver) }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func syncAppearance() {
        let style = Theme.targetInterfaceStyle
        overrideUserInterfaceStyle = style
        viewIfLoaded?.overrideUserInterfaceStyle = style
        navigationController?.overrideUserInterfaceStyle = style
        navigationController?.navigationBar.overrideUserInterfaceStyle = style
    }
    
    override func viewDidLoad() {
        super.viewDidLoad()
        syncAppearance()
        appearanceObserver = NotificationCenter.default.addObserver(
            forName: .eeveeAppearanceChanged, object: nil, queue: .main
        ) { [weak self] _ in
            self?.syncAppearance()
        }
        
        let hostingController = UIHostingController(rootView: settingsView)
        hostingController.view.translatesAutoresizingMaskIntoConstraints = false
        hostingController.view.backgroundColor = .clear
        
        view.addSubview(hostingController.view)
        addChild(hostingController)
        hostingController.didMove(toParent: self)
        
        NSLayoutConstraint.activate([
            hostingController.view.topAnchor.constraint(equalTo: view.topAnchor),
            hostingController.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            hostingController.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            hostingController.view.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        syncAppearance()
    }
    
    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        // Become first responder so we can receive motion events
        becomeFirstResponder()
    }
    
    override var canBecomeFirstResponder: Bool { true }
    
    override func motionEnded(_ motion: UIEvent.EventSubtype, with event: UIEvent?) {
        super.motionEnded(motion, with: event)
        guard motion == .motionShake, !hasShownSpecialLicense else { return }
        hasShownSpecialLicense = true
        
        let alert = UIAlertController(
            title: "Special License Detected",
            message: "Hysan didn’t catch Elsa, but the future still has someone for him.",
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "Good luck, Hysan", style: .default))
        WindowHelper.shared.present(alert)
    }
    
    @objc func openRepositoryUrl(_ sender: UIButton) {
        UIApplication.shared.open(URL(string: "https://github.com/jaydenjcpy/EeveeSpotifyReincarnated")!)
    }
}
