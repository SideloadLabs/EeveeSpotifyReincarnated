import Orion
import UIKit

// Spotify's status bar for Offline / No Internet / Slow Connection / Private Session
// (LimitedExperienceIndicatorBar) slides in above the tab bar and pushes the whole layout up
// by its height, squeezing the tab bar and mini player: the content above it is pinned
// bottom-to-top to the bar. Here that pin is moved to the bar's bottom (the screen's bottom) and
// the bar is hidden, so nothing moves; its message shows instead as a floating Liquid Glass capsule at the top of the
// screen: it drops in with a spring, shrinks to just the icon after a few seconds, opens again
// on tap or when the message changes, and flies away when Spotify hides the bar.

struct GlassStatusBannerGroup: HookGroup {}

/// Set when the floating banner is active, so the in-place pill styling in GlassTabBar stands down.
enum GlassStatusBannerState {
    static var floating = false
}

class GlassStatusBannerHook: ClassHook<UIView> {
    typealias Group = GlassStatusBannerGroup
    static let targetName = "_TtC44LimitedExperienceIndicator_MessageBarRuntime29LimitedExperienceIndicatorBar"

    func layoutSubviews() {
        orig.layoutSubviews()
        if #available(iOS 26.0, *) { GlassStatusBanner.shared.track(target) }
    }

    func didMoveToWindow() {
        orig.didMoveToWindow()
        if #available(iOS 26.0, *) { GlassStatusBanner.shared.track(target) }
    }
}

@available(iOS 26.0, *)
final class GlassStatusBanner: NSObject {
    static let shared = GlassStatusBanner()

    private weak var bar: UIView?
    private weak var heightConstraint: NSLayoutConstraint?
    private var observation: NSKeyValueObservation?
    private weak var replacedPin: NSLayoutConstraint?
    /// Spotify wants the bar on screen.
    private var wanted = false
    private var loggedLayout = false

    // MARK: Spotify's bar

    func track(_ bar: UIView) {
        if bar !== self.bar {
            self.bar = bar
            observation = nil
            heightConstraint = Self.heightConstraint(of: bar)
            if let constraint = heightConstraint {
                observation = constraint.observe(\.constant, options: [.initial, .new]) { [weak self] constraint, _ in
                    let value = constraint.constant
                    DispatchQueue.main.async { self?.constantChanged(to: value) }
                }
            }
            writeDebugLog("[StatusBanner] bar found, height constraint \(heightConstraint.map { "\($0.constant)" } ?? "none")")
        }
        guard bar.window != nil else { return }
        unpinContent(from: bar)
        if !loggedLayout, bar.bounds.height > 0 || wanted {
            loggedLayout = true
            logLayout(bar)
        }
        bar.alpha = 0
        bar.isUserInteractionEnabled = false
        if heightConstraint == nil {
            // No constraint to watch: go by the bar's own size and whether it has a message.
            setWanted(bar.bounds.height > 1 && !(message(in: bar)?.isEmpty ?? true))
        }
        if wanted { pill.update(text: message(in: bar), icon: icon(in: bar), in: bar.window) }
    }

    /// Spotify gives the bar its height to show it and zero to hide it.
    private func constantChanged(to value: CGFloat) {
        writeDebugLog("[StatusBanner] Spotify set the bar height to \(value)")
        setWanted(value > 0.5)
    }

    /// The content above is pinned with its bottom to the bar's top; pin it to the bar's bottom
    /// instead, which is the bottom of the screen, so a showing bar takes no room.
    private func unpinContent(from bar: UIView) {
        guard let superview = bar.superview, replacedPin?.isActive != true else { return }
        for pin in superview.constraints where pin.isActive {
            let other: AnyObject?
            if pin.secondItem === bar, pin.secondAttribute == .top, pin.firstAttribute == .bottom {
                other = pin.firstItem
            } else if pin.firstItem === bar, pin.firstAttribute == .top, pin.secondAttribute == .bottom {
                other = pin.secondItem
            } else {
                continue
            }
            guard let other else { continue }
            let replacement = NSLayoutConstraint(item: other, attribute: .bottom, relatedBy: .equal,
                                                 toItem: bar, attribute: .bottom, multiplier: 1, constant: 0)
            replacement.priority = pin.priority
            replacement.identifier = "EeveeStatusBannerPin"
            pin.isActive = false
            replacement.isActive = true
            replacedPin = replacement
            writeDebugLog("[StatusBanner] content \(NSStringFromClass(type(of: other)).suffix(40)) pinned to the screen bottom")
            return
        }
    }

    private func setWanted(_ wanted: Bool) {
        guard wanted != self.wanted else { return }
        self.wanted = wanted
        if wanted, let bar {
            pill.show(text: message(in: bar), icon: icon(in: bar), in: bar.window)
        } else if !wanted {
            pill.hide()
        }
    }

    /// The bar's height constraint, read from its Swift ivar, else the plain height constraint on it.
    private static func heightConstraint(of bar: UIView) -> NSLayoutConstraint? {
        var cls: AnyClass? = type(of: bar)
        while let current = cls, current != UIView.self {
            if let ivar = class_getInstanceVariable(current, "barHeightConstraint"),
               let constraint = object_getIvar(bar, ivar) as? NSLayoutConstraint {
                return constraint
            }
            cls = class_getSuperclass(current)
        }
        return bar.constraints.first {
            $0.firstItem === bar && $0.firstAttribute == .height && $0.secondItem == nil && $0.isActive
        }
    }

    private func message(in bar: UIView) -> String? {
        let labels = bar.eeveeAll(UILabel.self)
        let label = labels.first { $0.accessibilityIdentifier == "LimitedExperienceIndicatorBar.Label" && !($0.text ?? "").isEmpty }
            ?? labels.first { !($0.text ?? "").isEmpty }
        return label?.text
    }

    private func icon(in bar: UIView) -> UIImage? {
        bar.eeveeAll(UIImageView.self).first { $0.image != nil && $0.bounds.width <= 32 }?.image
    }

    private func logLayout(_ bar: UIView) {
        var chain = [String]()
        var view: UIView? = bar
        while let current = view, chain.count < 8 {
            chain.append("\(NSStringFromClass(type(of: current)).suffix(40)) \(Int(current.frame.height))")
            view = current.superview
        }
        writeDebugLog("[StatusBanner] frame \(bar.frame), chain " + chain.joined(separator: " < "))
        if let superview = bar.superview {
            let related = superview.constraints.filter { $0.firstItem === bar || $0.secondItem === bar }
            writeDebugLog("[StatusBanner] constraints to bar " + related.map { "\($0.firstAttribute.rawValue)-\($0.secondAttribute.rawValue) \($0.constant)" }.joined(separator: ", "))
        }
    }

    // MARK: The capsule

    private lazy var pill = StatusPill()
}

@available(iOS 26.0, *)
private final class StatusPill: NSObject {
    private let container = UIView()
    private let glass = UIVisualEffectView(effect: {
        let effect = UIGlassEffect(style: .regular)
        effect.isInteractive = true
        return effect
    }())
    private let iconView = UIImageView()
    private let label = UILabel()
    private var expanded = true
    private var visible = false
    private var collapseWork: DispatchWorkItem?
    private var text: String?

    private let height: CGFloat = 40

    override init() {
        super.init()
        container.overrideUserInterfaceStyle = .dark
        container.accessibilityIdentifier = "EeveeStatusPill"
        glass.cornerConfiguration = .capsule()
        container.addSubview(glass)
        iconView.tintColor = .white
        iconView.contentMode = .scaleAspectFit
        label.font = .systemFont(ofSize: 14, weight: .semibold)
        label.textColor = .white
        label.lineBreakMode = .byTruncatingTail
        glass.contentView.addSubview(iconView)
        glass.contentView.addSubview(label)
        container.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped)))
    }

    func show(text: String?, icon: UIImage?, in window: UIWindow?) {
        guard let window else { return }
        apply(text: text, icon: icon)
        attach(to: window)
        if visible { return expand() }
        visible = true
        expanded = true
        layout(in: window)
        container.alpha = 0
        container.transform = CGAffineTransform(translationX: 0, y: -height * 1.6).scaledBy(x: 0.6, y: 0.6)
        UIView.animate(springDuration: 0.6, bounce: 0.32) {
            self.container.alpha = 1
            self.container.transform = .identity
        }
        scheduleCollapse()
    }

    func update(text: String?, icon: UIImage?, in window: UIWindow?) {
        guard visible, let window else { return show(text: text, icon: icon, in: window) }
        attach(to: window)
        let changed = text != self.text
        apply(text: text, icon: icon)
        if changed { expand() } else if container.bounds.width == 0 { layout(in: window) }
    }

    func hide() {
        guard visible else { return }
        visible = false
        collapseWork?.cancel()
        UIView.animate(springDuration: 0.45, bounce: 0) {
            self.container.alpha = 0
            self.container.transform = CGAffineTransform(translationX: 0, y: -self.height * 1.6).scaledBy(x: 0.7, y: 0.7)
        } completion: { _ in
            guard !self.visible else { return }
            self.container.removeFromSuperview()
            self.container.transform = .identity
        }
    }

    private func apply(text: String?, icon: UIImage?) {
        self.text = text
        label.text = text
        iconView.image = (icon ?? UIImage(systemName: "wifi.exclamationmark"))?.withRenderingMode(.alwaysTemplate)
    }

    private func attach(to window: UIWindow) {
        if container.superview !== window { window.addSubview(container) }
        else if window.subviews.last !== container { window.bringSubviewToFront(container) }
    }

    private func layout(in window: UIWindow) {
        let iconSide: CGFloat = 18
        let inset: CGFloat = (height - iconSide) / 2
        let maxWidth = window.bounds.width - 40
        let textWidth = min(label.sizeThatFits(CGSize(width: maxWidth, height: height)).width, maxWidth - height - 16)
        let width = expanded && !(text ?? "").isEmpty ? inset + iconSide + 8 + textWidth + 16 : height
        let top = window.safeAreaInsets.top + 6
        container.bounds = CGRect(x: 0, y: 0, width: width, height: height)
        container.center = CGPoint(x: window.bounds.midX, y: top + height / 2)
        glass.frame = container.bounds
        iconView.frame = CGRect(x: expanded ? inset : (height - iconSide) / 2, y: inset, width: iconSide, height: iconSide)
        label.frame = CGRect(x: inset + iconSide + 8, y: 0, width: textWidth, height: height)
        label.alpha = expanded ? 1 : 0
    }

    private func expand() {
        guard let window = container.window else { return }
        expanded = true
        UIView.animate(springDuration: 0.5, bounce: 0.25) { self.layout(in: window) }
        scheduleCollapse()
    }

    private func collapse() {
        guard visible, expanded, let window = container.window else { return }
        expanded = false
        UIView.animate(springDuration: 0.5, bounce: 0.2) { self.layout(in: window) }
    }

    private func scheduleCollapse() {
        collapseWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.collapse() }
        collapseWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 4, execute: work)
    }

    @objc private func tapped() {
        if expanded { collapse() } else { expand() }
    }
}

private extension UIView {
    func eeveeAll<T: UIView>(_ type: T.Type) -> [T] {
        var found = [T]()
        var stack: [UIView] = [self]
        while let view = stack.popLast() {
            if let match = view as? T { found.append(match) }
            stack.append(contentsOf: view.subviews.reversed())
        }
        return found
    }
}
