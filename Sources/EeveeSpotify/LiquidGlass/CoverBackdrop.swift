import UIKit

// Blurred cover behind a page: the cover shrunk until no shape survives, blurred, under a scrim that ends near black (or white in Light mode).
// `flowing`: the cover's colours flow instead (FlowingArtView, a Kawarp port), where Metal can draw them.
final class CoverBackdrop: UIView {
    private let imageView = UIImageView()
    private let blur = UIVisualEffectView()
    private let scrim = GradientView()
    private var flow: FlowingArtView?
    private let tracker = CoverTracker()
    private let bottomAlpha: CGFloat
    private let alwaysDark: Bool
    private var appearanceObserver: NSObjectProtocol?
    private weak var source: UIImage?

    func track(_ cover: UIImageView?) {
        tracker.track(cover) { [weak self] in self?.show($0) }
    }

    init(bottomAlpha: CGFloat = 0.94, alwaysDark: Bool = false, flowing: Bool = false) {
        self.bottomAlpha = bottomAlpha
        self.alwaysDark = alwaysDark
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        clipsToBounds = true
        autoresizingMask = [.flexibleWidth, .flexibleHeight]

        if flowing, FlowingArtView.isSupported {
            let flow = FlowingArtView()
            self.flow = flow
            addSubview(flow)
            // The flow is already dimmed (Spicy Lyrics' brightness 0.65); only the controls get a touch more.
            scrim.gradient.locations = [0, 0.55, 1]
            scrim.gradient.colors = [0.0, 0.0, 0.3].map { UIColor(white: 0, alpha: $0).cgColor }
            addSubview(scrim)
            return
        }

        imageView.contentMode = .scaleAspectFill
        imageView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        addSubview(imageView)

        blur.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        addSubview(blur)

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
        if let flow {
            flow.show(cover)
            return
        }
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
