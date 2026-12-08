import UIKit

// Blurred cover behind a page: the cover shrunk until no shape survives, blurred, under a scrim that ends near black (or white in Light mode).
final class CoverBackdrop: UIView {
    private let imageView = UIImageView()
    private let blur = UIVisualEffectView()
    private let accentWash = UIView()
    private let scrim = GradientView()
    private let tracker = CoverTracker()
    private let bottomAlpha: CGFloat
    private let alwaysDark: Bool
    private var appearanceObserver: NSObjectProtocol?
    private weak var source: UIImage?
    private var accent: UIColor?

    func track(_ cover: UIImageView?) {
        tracker.track(cover) { [weak self] in self?.show($0) }
    }

    init(bottomAlpha: CGFloat = 0.94, alwaysDark: Bool = false) {
        self.bottomAlpha = bottomAlpha
        self.alwaysDark = alwaysDark
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        clipsToBounds = true
        autoresizingMask = [.flexibleWidth, .flexibleHeight]

        imageView.contentMode = .scaleAspectFill
        imageView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        addSubview(imageView)

        blur.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        addSubview(blur)

        // The appearance accent as a wash over the blurred cover,
        // under the scrim: the backdrop takes the accent's hue while
        // the scrim still ends near black, so foreground content
        // keeps the contrast it has today. Hidden unless a caller
        // sets an accent (only the NPV backdrop does); with no wash
        // the backdrop is exactly the pre-accent one.
        accentWash.isUserInteractionEnabled = false
        accentWash.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        accentWash.isHidden = true
        addSubview(accentWash)

        scrim.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        scrim.gradient.locations = [0, 0.5, 1]
        addSubview(scrim)

        applyAppearance()
        if !alwaysDark {
            appearanceObserver = NotificationCenter.default.addObserver(
                forName: .eeveeAppearanceChanged, object: nil, queue: .main
            ) { [weak self] _ in
                self?.applyAppearance()
            }
        }
    }

    deinit {
        if let appearanceObserver { NotificationCenter.default.removeObserver(appearanceObserver) }
    }

    /// The accent wash's strength over the blurred cover, before the
    /// scrim darkens it further toward the bottom.
    private static let accentWashAlpha: CGFloat = 0.6

    /// Set (or clear, with nil) the accent wash. Called by the NPV
    /// backdrop on layout passes with the live stored accent, so an
    /// accent change reaches the backdrop without a relaunch —
    /// unlike the color swaps, which work from the launch snapshot.
    func setAccentColor(_ color: UIColor?) {
        guard color != accent else { return }
        accent = color
        accentWash.backgroundColor = color?.withAlphaComponent(Self.accentWashAlpha)
        accentWash.isHidden = color == nil
    }

    required init?(coder: NSCoder) { nil }

    private func applyAppearance() {
        let light = !alwaysDark && Theme.isLight
        blur.effect = UIBlurEffect(style: light ? .systemUltraThinMaterialLight : .systemUltraThinMaterialDark)
        let white: CGFloat = light ? 1 : 0
        let stops: [CGFloat] = light ? [0.55, 0.80, bottomAlpha] : [0.35, 0.6, bottomAlpha]
        scrim.gradient.colors = stops.map { UIColor(white: white, alpha: $0).cgColor }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        subviews.forEach { $0.frame = bounds }
    }

    func show(_ cover: UIImage?) {
        guard let cover, cover !== source else { return }
        source = cover
        let sample = Self.downsample(cover)
        UIView.transition(with: imageView, duration: 0.3, options: .transitionCrossDissolve) { self.imageView.image = sample }
    }

    private static func downsample(_ image: UIImage) -> UIImage {
        let format = UIGraphicsImageRendererFormat.preferred()
        format.scale = 1
        format.opaque = true
        let size = CGSize(width: 48, height: 48)
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in image.draw(in: CGRect(origin: .zero, size: size)) }
    }
}

final class GradientView: UIView {
    override class var layerClass: AnyClass { CAGradientLayer.self }
    var gradient: CAGradientLayer { layer as! CAGradientLayer }
}

// The cover itself across the top of a page, fading into black (or white in Light mode).
final class HeroCover: UIView {
    private let imageView = UIImageView()
    private let fade = CAGradientLayer()
    private let tracker = CoverTracker()
    private var appearanceObserver: NSObjectProtocol?
    private weak var source: UIImage?

    func track(_ cover: UIImageView?) {
        tracker.track(cover) { [weak self] in self?.show($0) }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        clipsToBounds = true
        backgroundColor = Theme.isLight ? .white : .black
        autoresizingMask = [.flexibleWidth, .flexibleHeight]
        imageView.contentMode = .scaleAspectFill
        imageView.clipsToBounds = true
        addSubview(imageView)
        fade.colors = [UIColor.black.cgColor, UIColor.black.cgColor, UIColor.clear.cgColor]
        fade.locations = [0, 0.6, 1]
        imageView.layer.mask = fade
        appearanceObserver = NotificationCenter.default.addObserver(
            forName: .eeveeAppearanceChanged, object: nil, queue: .main
        ) { [weak self] _ in
            self?.backgroundColor = Theme.isLight ? .white : .black
        }
    }

    deinit {
        if let appearanceObserver { NotificationCenter.default.removeObserver(appearanceObserver) }
    }

    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        let side = bounds.width
        imageView.frame = CGRect(x: 0, y: 0, width: side, height: min(side * 1.1, bounds.height))
        fade.frame = imageView.bounds
    }

    func show(_ cover: UIImage?) {
        guard let cover, cover !== source else { return }
        source = cover
        UIView.transition(with: imageView, duration: 0.3, options: .transitionCrossDissolve) { self.imageView.image = cover }
    }
}

private final class CoverTracker {
    private weak var tracked: UIImageView?
    private var observation: NSKeyValueObservation?

    func track(_ cover: UIImageView?, _ show: @escaping (UIImage?) -> Void) {
        guard let cover, cover !== tracked else { return }
        tracked = cover
        observation = cover.observe(\.image, options: [.initial, .new]) { view, _ in
            DispatchQueue.main.async { show(view.image) }
        }
    }
}
