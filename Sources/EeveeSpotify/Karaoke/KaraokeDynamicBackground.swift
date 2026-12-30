import SwiftUI
import UIKit
import CoreImage

struct KaraokeDynamicBackground: UIViewRepresentable {
    let albumArt: UIImage
    var animated: Bool = true

    func makeUIView(context: Context) -> KaraokeDynamicBackgroundView {
        let view = KaraokeDynamicBackgroundView()
        view.isAnimated = animated
        view.setArtwork(albumArt)
        return view
    }

    func updateUIView(_ uiView: KaraokeDynamicBackgroundView, context: Context) {
        uiView.isAnimated = animated
        uiView.setArtwork(albumArt)
    }
}

final class KaraokeDynamicBackgroundView: UIView {
    private static let context = CIContext(options: [.cacheIntermediates: false])

    private let layers = [CALayer(), CALayer(), CALayer()]
    private let shade = CALayer()
    private var artwork: UIImage?
    private var sigma = -1.0
    private var animatedSize = CGSize.zero
    /// False for the static mini-card backdrop: one blurred frame, no repeating Core Animation spin.
    var isAnimated = true {
        didSet {
            guard oldValue != isAnimated else { return }
            if isAnimated {
                restart()
            } else {
                stopAnimations()
            }
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        clipsToBounds = true
        isUserInteractionEnabled = false
        backgroundColor = .black
        for item in layers {
            item.contentsGravity = .resizeAspectFill
            layer.addSublayer(item)
        }
        shade.backgroundColor = UIColor.black.withAlphaComponent(0.38).cgColor
        layer.addSublayer(shade)
    }

    required init?(coder: NSCoder) {
        return nil
    }

    func setArtwork(_ image: UIImage) {
        let wanted = 2 + UserDefaults.karaokeOptions.blurIntensity * 3.5
        guard image !== artwork || wanted != sigma, let cgImage = image.cgImage else { return }
        artwork = image
        sigma = wanted
        guard let base = Self.blurred(cgImage, sigma: wanted) else { return }
        let feathered = Self.feathered(base)
        layers[0].contents = base
        layers[1].contents = feathered
        layers[2].contents = feathered
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        shade.frame = bounds
        guard bounds.size != animatedSize, bounds.width > 0, bounds.height > 0 else { return }
        animatedSize = bounds.size
        restart()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil {
            if animatedSize != .zero { restart() }
        } else {
            stopAnimations()
        }
    }

    private func stopAnimations() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for item in layers { item.removeAllAnimations() }
        CATransaction.commit()
    }

    private func restart() {
        guard bounds.width > 0, bounds.height > 0 else { return }
        let diagonal = hypot(bounds.width, bounds.height)
        let sides: [CGFloat] = [diagonal * 1.15, diagonal * 0.85, diagonal * 0.7]
        let centers = [
            CGPoint(x: bounds.midX, y: bounds.midY),
            CGPoint(x: bounds.width * 0.2, y: bounds.height * 0.25),
            CGPoint(x: bounds.width * 0.8, y: bounds.height * 0.75)
        ]
        let durations: [CFTimeInterval] = [44, 31, 23]

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (index, item) in layers.enumerated() {
            item.bounds = CGRect(x: 0, y: 0, width: sides[index], height: sides[index])
            item.position = centers[index]
            item.removeAllAnimations()
            guard isAnimated else { continue }
            let spin = CABasicAnimation(keyPath: "transform.rotation.z")
            spin.fromValue = 0
            spin.toValue = (index == 1 ? -2.0 : 2.0) * Double.pi
            spin.duration = durations[index]
            spin.repeatCount = .infinity
            spin.isRemovedOnCompletion = false
            item.add(spin, forKey: "spin")
        }
        CATransaction.commit()
    }

    private static func blurred(_ image: CGImage, sigma: Double) -> CGImage? {
        let input = CIImage(cgImage: image)
        let scale = 96 / max(input.extent.width, 1)
        let small = input.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let output = small
            .clampedToExtent()
            .applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 1.6])
            .applyingGaussianBlur(sigma: sigma)
            .cropped(to: small.extent)
        return context.createCGImage(output, from: small.extent)
    }

    private static func feathered(_ image: CGImage) -> CGImage {
        let size = CGSize(width: 96, height: 96)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        let rendered = UIGraphicsImageRenderer(size: size, format: format).image { renderer in
            UIImage(cgImage: image).draw(in: CGRect(origin: .zero, size: size))
            let colors = [UIColor.black.cgColor, UIColor.black.withAlphaComponent(0).cgColor] as CFArray
            guard let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0.35, 1]) else { return }
            renderer.cgContext.setBlendMode(.destinationIn)
            let center = CGPoint(x: 48, y: 48)
            renderer.cgContext.drawRadialGradient(gradient, startCenter: center, startRadius: 0, endCenter: center, endRadius: 48, options: .drawsAfterEndLocation)
        }
        return rendered.cgImage ?? image
    }
}
