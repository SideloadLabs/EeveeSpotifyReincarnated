import UIKit

final class TouchFreezeProbe: NSObject, UIGestureRecognizerDelegate {
    static let shared = TouchFreezeProbe()

    private var installedWindows = NSHashTable<UIWindow>.weakObjects()
    private var timer: Timer?
    private var lastTick = CFAbsoluteTimeGetCurrent()

    func start() {
        guard timer == nil else { return }
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func tick() {
        let now = CFAbsoluteTimeGetCurrent()
        let gap = now - lastTick
        lastTick = now
        guard UIApplication.shared.applicationState == .active else { return }
        if gap > 1.5 {
            writeDebugLog("[Freeze] main thread stalled for \(String(format: "%.1f", gap)) s")
        }
        if UIApplication.shared.isIgnoringInteractionEvents {
            writeDebugLog("[Freeze] the app is ignoring interaction events")
        }
        for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
            for window in scene.windows where !installedWindows.contains(window) {
                let press = UILongPressGestureRecognizer(target: self, action: #selector(touched(_:)))
                press.minimumPressDuration = 0
                press.cancelsTouchesInView = false
                press.delaysTouchesEnded = false
                press.delegate = self
                window.addGestureRecognizer(press)
                installedWindows.add(window)
            }
        }
    }

    @objc private func touched(_ press: UILongPressGestureRecognizer) {
        guard press.state == .began, let window = press.view as? UIWindow else { return }
        var view = window.hitTest(press.location(in: window), with: nil)
        var chain: [String] = []
        while let current = view, chain.count < 5 {
            chain.append(NSStringFromClass(type(of: current)))
            view = current.superview
        }
        var presented = window.rootViewController
        while let next = presented?.presentedViewController { presented = next }
        let top = presented.map { NSStringFromClass(type(of: $0)) } ?? "none"
        writeDebugLog("[Freeze] touch on \(chain.joined(separator: " < ")) top=\(top)")
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        true
    }
}
