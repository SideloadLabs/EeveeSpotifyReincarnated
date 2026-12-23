import AVFoundation
import CoreImage
import MediaPlayer
import Orion
import UIKit
import Vision

/// Full-screen animated artwork on the Lock Screen (iOS 26's 3:4 / 1:1 animated artwork, the
/// way Apple Music shows it) for songs without a Spotify Canvas.
///
/// From the cover alone a short looping video is made on the device: Vision lifts the main
/// subject off the cover; the rest of the cover drifts slowly, softened and dimmed around the
/// subject, while the subject floats above it with a soft shadow. Without a clear subject the
/// whole cover drifts. Each video is made once per song and size, and cached.
/// Spotify's own animated artwork (Canvas) is left alone.
struct LockScreenArtworkGroup: HookGroup {}

class LockScreenNowPlayingHook: ClassHook<MPNowPlayingInfoCenter> {
    typealias Group = LockScreenArtworkGroup

    func setNowPlayingInfo(_ info: [String: Any]?) {
        guard #available(iOS 26.0, *), let info else {
            orig.setNowPlayingInfo(info)
            return
        }
        orig.setNowPlayingInfo(LockScreenArtwork.decorate(info))
    }
}

func activateLockScreenArtwork() {
    guard #available(iOS 26.0, *), UserDefaults.playerExtrasOptions.lockScreenArtwork else { return }
    LockScreenArtworkGroup().activate()
    writeDebugLog("[LockArtwork] active, keys \(MPNowPlayingInfoCenter.supportedAnimatedArtworkKeys)")
}

@available(iOS 26.0, *)
enum LockScreenArtwork {
    private static var currentID: String?
    private static var currentArtwork: MPMediaItemAnimatedArtwork?
    private static var loggedCanvas = false
    /// The last artwork object looked at, and what it held: its fingerprint, or nil for a placeholder.
    private static weak var seenArtwork: MPMediaItemArtwork?
    private static var seenPrint: String?
    private static var seenCover: UIImage?

    static func isCurrent(_ id: String) -> Bool { currentID == id }

    static func decorate(_ info: [String: Any]) -> [String: Any] {
        let keys = MPNowPlayingInfoCenter.supportedAnimatedArtworkKeys.filter {
            $0 == MPNowPlayingInfoProperty3x4AnimatedArtwork || $0 == MPNowPlayingInfoProperty1x1AnimatedArtwork
        }
        guard !keys.isEmpty else { return info }
        // Spotify's own Canvas artwork wins.
        if info[MPNowPlayingInfoProperty3x4AnimatedArtwork] != nil {
            if !loggedCanvas {
                loggedCanvas = true
                writeDebugLog("[LockArtwork] Spotify supplies its own animated artwork, left alone")
            }
            return info
        }
        let title = info[MPMediaItemPropertyTitle] as? String ?? ""
        let artist = info[MPMediaItemPropertyArtist] as? String ?? ""
        let album = info[MPMediaItemPropertyAlbumTitle] as? String ?? ""
        guard !title.isEmpty, let artwork = info[MPMediaItemPropertyArtwork] as? MPMediaItemArtwork else { return info }

        // Spotify first hands over its grey placeholder and swaps the real cover in later, so
        // the picture itself is part of the identity, and a placeholder gets no animation.
        if artwork !== seenArtwork {
            seenArtwork = artwork
            let cover = artwork.image(at: CGSize(width: 1024, height: 1024))
            seenCover = cover
            seenPrint = cover.flatMap(CoverPrint.make)
            if seenPrint == nil { writeDebugLog("[LockArtwork] placeholder or missing cover, static artwork kept") }
        }
        guard let print = seenPrint, let cover = seenCover else { return info }
        let options = UserDefaults.playerExtrasOptions
        let style = LockArtworkStudio.Style(lift: options.lockScreenLift, rim: options.lockScreenLift && options.lockScreenRim)
        // The style is part of the identity, so changing a setting makes a new video.
        let id = "eevee-v5-\(style.tag)-" + stableHash("\(title)|\(artist)|\(album)|\(print)")

        if id != currentID || currentArtwork == nil {
            currentID = id
            currentArtwork = make(id: id, cover: cover, style: style)
            writeDebugLog("[LockArtwork] new song \(id), cover \(Int(cover.size.width * cover.scale))px")
        }
        guard let animated = currentArtwork else { return info }
        var decorated = info
        for key in keys { decorated[key] = animated }
        return decorated
    }

    private static func make(id: String, cover: UIImage, style: LockArtworkStudio.Style) -> MPMediaItemAnimatedArtwork {
        let studio = LockArtworkStudio(id: id, cover: cover, style: style)
        return MPMediaItemAnimatedArtwork(artworkID: id, previewImageRequestHandler: { size, completion in
            studio.preview(size: size, completion: completion)
        }, videoAssetFileURLRequestHandler: { size, completion in
            studio.video(size: size, completion: completion)
        })
    }

    /// FNV-1a: stable across launches, unlike Hasher.
    static func stableHash(_ text: String) -> String {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x100000001b3
        }
        return String(hash, radix: 16)
    }
}

/// Makes the preview frame and the looping video for one cover.
@available(iOS 26.0, *)
final class LockArtworkStudio {
    private static let queue = DispatchQueue(label: "eevee.lockartwork", qos: .utility)
    private static let context = CIContext(options: [.cacheIntermediates: false, .priorityRequestLow: true])
    private static let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    static let period: Double = 12
    static let fps: Int32 = 30

    struct Style {
        /// Lift the main subject off the cover.
        var lift: Bool
        /// A faint rim around the lifted subject.
        var rim: Bool
        var tag: String { (lift ? "L" : "l") + (rim ? "R" : "r") }
    }

    private let id: String
    private let style: Style
    private let cover: UIImage
    private var layers: Layers?
    private var pending = [String: [(URL?) -> Void]]()

    /// Everything that doesn't change per frame, in cover coordinates.
    private struct Layers {
        let side: CGFloat
        let background: CIImage
        let subject: CIImage?
        let shadow: CIImage?
        let glow: CIImage?
        let centroid: CGPoint
    }

    init(id: String, cover: UIImage, style: Style) {
        self.id = id
        self.style = style
        self.cover = cover
    }

    // MARK: Requests

    func preview(size: CGSize, completion: @escaping (UIImage?) -> Void) {
        Self.queue.async {
            guard let layers = self.prepared() ?? self.plain() else { return completion(self.cover) }
            let output = Self.outputSize(size)
            let frame = self.frame(layers, at: 0, size: output)
            guard let image = Self.context.createCGImage(frame, from: CGRect(origin: .zero, size: output)) else { return completion(self.cover) }
            completion(UIImage(cgImage: image))
        }
    }

    /// Without the subject: the whole cover drifts. Used when anything about the lift fails.
    private func plain() -> Layers? {
        guard let layers = prepared() else { return nil }
        guard layers.subject != nil else { return layers }
        return Layers(side: layers.side, background: original ?? layers.background, subject: nil, shadow: nil, glow: nil, centroid: layers.centroid)
    }

    private var original: CIImage?

    func video(size: CGSize, completion: @escaping (URL?) -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            guard LockScreenArtwork.isCurrent(self.id) else { return completion(nil) }
            self.render(size: size, completion: completion)
        }
    }

    private func render(size: CGSize, completion: @escaping (URL?) -> Void) {
        let output = Self.outputSize(size)
        let url = Self.directory.appendingPathComponent("\(id)_\(Int(output.width))x\(Int(output.height)).mp4")
        Self.queue.async {
            if FileManager.default.fileExists(atPath: url.path) { return completion(url) }
            if ProcessInfo.processInfo.isLowPowerModeEnabled { return completion(nil) }
            let key = url.lastPathComponent
            if self.pending[key] != nil {
                self.pending[key]?.append(completion)
                return
            }
            self.pending[key] = [completion]
            let start = CFAbsoluteTimeGetCurrent()
            var result: URL?
            // With the lifted subject first; on any failure, the plain drifting cover.
            for layers in [self.prepared(), self.plain()].compactMap({ $0 }) {
                do {
                    try self.write(layers, size: output, to: url)
                    result = url
                    writeDebugLog("[LockArtwork] video \(key)\(layers.subject == nil ? " plain" : " lifted") in \(Int((CFAbsoluteTimeGetCurrent() - start) * 1000)) ms")
                    break
                } catch {
                    writeDebugLog("[LockArtwork] video failed \(error)")
                }
            }
            self.layers = nil
            self.original = nil
            Self.context.clearCaches()
            Self.prune()
            let waiting = self.pending.removeValue(forKey: key) ?? []
            waiting.forEach { $0(result) }
        }
    }

    // MARK: Layers

    private func prepared() -> Layers? {
        if let layers { return layers }
        guard let cg = CoverPrint.cgImage(cover) else { return nil }
        let base = CIImage(cgImage: cg)
        let side = min(base.extent.width, base.extent.height)
        // Square, origin at zero.
        let square = base.cropped(to: CGRect(x: (base.extent.width - side) / 2, y: (base.extent.height - side) / 2, width: side, height: side))
            .transformed(by: CGAffineTransform(translationX: -(base.extent.width - side) / 2, y: -(base.extent.height - side) / 2))
        let rect = CGRect(x: 0, y: 0, width: side, height: side)
        original = square

        var built = Layers(side: side, background: square, subject: nil, shadow: nil, glow: nil, centroid: CGPoint(x: side / 2, y: side / 2))
        if style.lift, let (mask, centroid) = Self.subjectMask(cg, size: side) {
            let soft = mask.applyingGaussianBlur(sigma: side * 0.002).cropped(to: rect)
            let subject = square.applyingFilter("CIBlendWithMask", parameters: [
                kCIInputBackgroundImageKey: CIImage.empty(), kCIInputMaskImageKey: soft,
            ])
            // The subject's spot is filled with the colours around it (normalised blur of the
            // cover with the subject cut out), so as the subject floats, what shows behind it
            // is background, not a second copy of it.
            let wide = mask.applyingFilter("CIMorphologyMaximum", parameters: [kCIInputRadiusKey: side * 0.015]).cropped(to: rect)
            let outside = wide.applyingFilter("CIColorInvert")
            let kept = square.applyingFilter("CIMultiplyCompositing", parameters: [kCIInputBackgroundImageKey: outside])
            let reach = side * 0.06
            let spreadColour = kept.clampedToExtent().applyingGaussianBlur(sigma: reach).cropped(to: rect)
            let spreadWeight = outside.clampedToExtent().applyingGaussianBlur(sigma: reach).cropped(to: rect)
                .applyingFilter("CIMaximumCompositing", parameters: [
                    kCIInputBackgroundImageKey: CIImage(color: CIColor(red: 0.03, green: 0.03, blue: 0.03)).cropped(to: rect),
                ])
            let fill = spreadWeight.applyingFilter("CIDivideBlendMode", parameters: [kCIInputBackgroundImageKey: spreadColour])
            let hole = wide.applyingGaussianBlur(sigma: side * 0.01).cropped(to: rect)
            let emptied = fill.applyingFilter("CIBlendWithMask", parameters: [
                kCIInputBackgroundImageKey: square, kCIInputMaskImageKey: hole,
            ])
            // Depth: the background goes a little soft and dark, the subject stays sharp.
            let background = emptied.clampedToExtent().applyingGaussianBlur(sigma: side * 0.005).cropped(to: rect)
                .applyingFilter("CIColorControls", parameters: [kCIInputBrightnessKey: -0.09, kCIInputSaturationKey: 1.05])
            let shadow = mask.applyingGaussianBlur(sigma: side * 0.03)
                .applyingFilter("CIColorMatrix", parameters: [
                    "inputRVector": CIVector(x: 0, y: 0, z: 0, w: 0), "inputGVector": CIVector(x: 0, y: 0, z: 0, w: 0),
                    "inputBVector": CIVector(x: 0, y: 0, z: 0, w: 0), "inputAVector": CIVector(x: 0.6, y: 0, z: 0, w: 0),
                ])
            // A barely-there rim around the lifted subject, in a light shade of the cover's own colour.
            let rim = Self.rimColour(of: square, in: rect)
            let glow = mask.applyingFilter("CIMorphologyMaximum", parameters: [kCIInputRadiusKey: side * 0.004])
                .applyingGaussianBlur(sigma: side * 0.008)
                .applyingFilter("CIColorMatrix", parameters: [
                    "inputRVector": CIVector(x: 0, y: 0, z: 0, w: 0), "inputGVector": CIVector(x: 0, y: 0, z: 0, w: 0),
                    "inputBVector": CIVector(x: 0, y: 0, z: 0, w: 0), "inputAVector": CIVector(x: 0.08, y: 0, z: 0, w: 0),
                    "inputBiasVector": CIVector(x: rim.r, y: rim.g, z: rim.b, w: 0),
                ])
            // Rendered once, so frames only move finished pictures around.
            let margin = rect.insetBy(dx: -side * 0.1, dy: -side * 0.1)
            built = Layers(side: side,
                           background: Self.bake(background, rect),
                           subject: Self.bake(subject, rect),
                           shadow: Self.bake(shadow, margin),
                           glow: Self.bake(glow, margin),
                           centroid: centroid)
        }
        layers = built
        return built
    }

    /// The cover's average colour, kept in hue but lifted to a light shade.
    private static func rimColour(of image: CIImage, in rect: CGRect) -> (r: CGFloat, g: CGFloat, b: CGFloat) {
        var pixel = [UInt8](repeating: 0, count: 4)
        let average = image.applyingFilter("CIAreaAverage", parameters: [kCIInputExtentKey: CIVector(cgRect: rect)])
        context.render(average, toBitmap: &pixel, rowBytes: 4, bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
                       format: .RGBA8, colorSpace: colorSpace)
        let colour = UIColor(red: CGFloat(pixel[0]) / 255, green: CGFloat(pixel[1]) / 255, blue: CGFloat(pixel[2]) / 255, alpha: 1)
        var hue: CGFloat = 0, saturation: CGFloat = 0, brightness: CGFloat = 0, alpha: CGFloat = 0
        colour.getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: &alpha)
        let light = UIColor(hue: hue, saturation: min(saturation, 0.55), brightness: max(brightness, 0.85), alpha: 1)
        var r: CGFloat = 1, g: CGFloat = 1, b: CGFloat = 1
        light.getRed(&r, green: &g, blue: &b, alpha: &alpha)
        return (r, g, b)
    }

    private static func bake(_ image: CIImage, _ rect: CGRect) -> CIImage {
        guard let cg = context.createCGImage(image, from: rect, format: .RGBA8, colorSpace: colorSpace) else { return image }
        return CIImage(cgImage: cg).transformed(by: CGAffineTransform(translationX: rect.minX, y: rect.minY))
    }

    /// The cover's foreground subjects as a mask (white = subject) in cover coordinates, and
    /// their centre. Nothing when there's no clear subject or it fills nearly the whole cover.
    private static func subjectMask(_ cg: CGImage, size side: CGFloat) -> (CIImage, CGPoint)? {
        let request = VNGenerateForegroundInstanceMaskRequest()
        let handler = VNImageRequestHandler(cgImage: cg, options: [:])
        do {
            try handler.perform([request])
            guard let observation = request.results?.first, !observation.allInstances.isEmpty else {
                writeDebugLog("[LockArtwork] no subject")
                return nil
            }
            // Vision also returns ground: a blurred strip of grass or floor along the bottom.
            // Lifting that looks wrong, so wide, low strips on the bottom edge stay put.
            var kept = IndexSet()
            var notes = [String]()
            for instance in observation.allInstances {
                let buffer = try observation.generateScaledMaskForImage(forInstances: IndexSet(integer: instance), from: handler)
                let stats = measure(CIImage(cvPixelBuffer: buffer), side: side)
                let ground = stats.touchesBottom && stats.box.width > 0.7 && stats.box.height < 0.45
                notes.append("#\(instance) \(Int(stats.coverage * 100))%\(ground ? " ground" : "")")
                if !ground, stats.coverage > 0.003 { kept.insert(instance) }
            }
            writeDebugLog("[LockArtwork] instances " + notes.joined(separator: ", "))
            guard !kept.isEmpty else { return nil }
            let buffer = try observation.generateScaledMaskForImage(forInstances: kept, from: handler)
            let mask = scaled(CIImage(cvPixelBuffer: buffer), side: side)
            let stats = measure(mask, side: side, alreadyScaled: true)
            writeDebugLog("[LockArtwork] subject coverage \(Int(stats.coverage * 100))%")
            guard stats.coverage > 0.02, stats.coverage < 0.92 else { return nil }
            return (mask, CGPoint(x: stats.centre.x * side, y: stats.centre.y * side))
        } catch {
            writeDebugLog("[LockArtwork] Vision failed \(error)")
            return nil
        }
    }

    private static func scaled(_ mask: CIImage, side: CGFloat) -> CIImage {
        let scale = side / max(mask.extent.width, mask.extent.height)
        return mask.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
    }

    private struct MaskStats {
        var coverage = 0.0
        /// Normalised, Core Image orientation (y up).
        var centre = CGPoint(x: 0.5, y: 0.5)
        var box = CGRect.zero
        var touchesBottom = false
    }

    /// Coverage, centre and bounding box from a 48 px copy.
    private static func measure(_ raw: CIImage, side: CGFloat, alreadyScaled: Bool = false) -> MaskStats {
        let mask = alreadyScaled ? raw : scaled(raw, side: side)
        let small = 48
        var pixels = [UInt8](repeating: 0, count: small * small * 4)
        let shrink = mask.transformed(by: CGAffineTransform(scaleX: CGFloat(small) / side, y: CGFloat(small) / side))
        context.render(shrink, toBitmap: &pixels, rowBytes: small * 4, bounds: CGRect(x: 0, y: 0, width: small, height: small),
                       format: .RGBA8, colorSpace: nil)
        var total = 0.0, sx = 0.0, sy = 0.0
        var minX = small, maxX = -1, minRow = small, maxRow = -1
        for row in 0..<small {
            for x in 0..<small {
                let value = Double(pixels[(row * small + x) * 4]) / 255
                total += value
                sx += value * Double(x)
                sy += value * Double(row)
                if value > 0.5 {
                    minX = min(minX, x); maxX = max(maxX, x)
                    minRow = min(minRow, row); maxRow = max(maxRow, row)
                }
            }
        }
        var stats = MaskStats()
        stats.coverage = total / Double(small * small)
        guard total > 0, maxX >= 0 else { return stats }
        let n = Double(small)
        // The bitmap's first row is the image's top; Core Image's y goes up.
        stats.centre = CGPoint(x: (sx / total + 0.5) / n, y: 1 - (sy / total + 0.5) / n)
        stats.box = CGRect(x: Double(minX) / n, y: 1 - Double(maxRow + 1) / n,
                           width: Double(maxX - minX + 1) / n, height: Double(maxRow - minRow + 1) / n)
        stats.touchesBottom = maxRow >= small - 2
        return stats
    }

    // MARK: Frames

    private static func outputSize(_ requested: CGSize) -> CGSize {
        var size = requested.width > 10 && requested.height > 10 ? requested : CGSize(width: 1080, height: 1440)
        let limit: CGFloat = 1600
        let scale = min(1, limit / max(size.width, size.height))
        size = CGSize(width: size.width * scale, height: size.height * scale)
        return CGSize(width: floor(size.width / 2) * 2, height: floor(size.height / 2) * 2)
    }

    /// One frame of the loop: everything moves on sines of the period, so it loops cleanly.
    private func frame(_ layers: Layers, at time: Double, size: CGSize) -> CIImage {
        let phase = 2 * Double.pi * time / Self.period
        let side = layers.side
        let fill = max(size.width, size.height) / side * 1.12
        let scale = fill * (1 + 0.02 * sin(phase))
        let dx = size.width * 0.03 * sin(phase)
        let dy = size.height * 0.018 * cos(phase)
        let place = CGAffineTransform(translationX: -side / 2, y: -side / 2)
            .concatenating(CGAffineTransform(scaleX: scale, y: scale))
            .concatenating(CGAffineTransform(translationX: size.width / 2 + dx, y: size.height / 2 + dy))
        let canvas = CGRect(origin: .zero, size: size)
        var image = layers.background.transformed(by: place)

        if let subject = layers.subject {
            // Lifted: a little larger around its own centre, drifting against the background
            // (parallax) and breathing up and down.
            let centre = layers.centroid.applying(place)
            // Comes forward and settles back once per loop, never fully flat.
            let lift = 1.075 + 0.035 * sin(phase + 0.8)
            let float = size.height * 0.012 * sin(2 * phase)
            let raise = CGAffineTransform(translationX: -centre.x, y: -centre.y)
                .concatenating(CGAffineTransform(scaleX: lift, y: lift))
                .concatenating(CGAffineTransform(translationX: centre.x - dx * 0.7, y: centre.y - dy * 0.7 + float))
            let moved = place.concatenating(raise)
            if let shadow = layers.shadow {
                // The higher it lifts, the further the shadow falls.
                let drop = size.height * (0.012 + 0.01 * (lift - 1.04) / 0.07)
                image = shadow.transformed(by: moved.concatenating(CGAffineTransform(translationX: 0, y: -drop)))
                    .composited(over: image)
            }
            if style.rim, let glow = layers.glow {
                image = glow.transformed(by: moved).composited(over: image)
            }
            image = subject.transformed(by: moved).composited(over: image)
        }
        return image.composited(over: CIImage(color: .black)).cropped(to: canvas)
    }

    private func write(_ layers: Layers, size: CGSize, to url: URL) throws {
        try FileManager.default.createDirectory(at: Self.directory, withIntermediateDirectories: true)
        let temp = url.deletingPathExtension().appendingPathExtension("tmp.mp4")
        try? FileManager.default.removeItem(at: temp)
        let writer = try AVAssetWriter(outputURL: temp, fileType: .mp4)
        let width = Int(size.width), height = Int(size.height)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.hevc,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: 5_000_000,
                AVVideoExpectedSourceFrameRateKey: Self.fps,
            ],
        ])
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
        ])
        guard writer.canAdd(input) else { throw CocoaError(.fileWriteUnknown) }
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        writer.startSession(atSourceTime: .zero)

        let frames = Int(Self.period * Double(Self.fps))
        let canvas = CGRect(origin: .zero, size: size)
        for index in 0..<frames {
            try autoreleasepool {
                while !input.isReadyForMoreMediaData {
                    guard writer.status == .writing else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
                    usleep(2000)
                }
                guard let pool = adaptor.pixelBufferPool else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
                var buffer: CVPixelBuffer?
                CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
                guard let buffer else { throw CocoaError(.fileWriteUnknown) }
                let image = frame(layers, at: Double(index) / Double(Self.fps), size: size)
                Self.context.render(image, to: buffer, bounds: canvas, colorSpace: Self.colorSpace)
                guard adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(index), timescale: Self.fps)) else {
                    throw writer.error ?? CocoaError(.fileWriteUnknown)
                }
            }
        }
        input.markAsFinished()
        let done = DispatchSemaphore(value: 0)
        writer.finishWriting { done.signal() }
        done.wait()
        guard writer.status == .completed else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        try? FileManager.default.removeItem(at: url)
        try FileManager.default.moveItem(at: temp, to: url)
    }

    // MARK: Cache

    static let directory: URL = (FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
        ?? URL(fileURLWithPath: NSTemporaryDirectory())).appendingPathComponent("EeveeLockArtwork", isDirectory: true)

    /// Keeps the 40 most recent videos.
    private static func prune() {
        let keys: [URLResourceKey] = [.contentModificationDateKey]
        guard let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: keys),
              files.count > 40 else { return }
        let sorted = files.sorted {
            let a = (try? $0.resourceValues(forKeys: Set(keys)).contentModificationDate) ?? .distantPast
            let b = (try? $1.resourceValues(forKeys: Set(keys)).contentModificationDate) ?? .distantPast
            return a > b
        }
        sorted.dropFirst(40).forEach { try? FileManager.default.removeItem(at: $0) }
    }
}

/// A small fingerprint of a cover, and the test for Spotify's placeholder: a flat grey
/// picture with a small glyph has almost no colour and almost no variation.
enum CoverPrint {
    static func cgImage(_ image: UIImage) -> CGImage? {
        if let cg = image.cgImage { return cg }
        let format = UIGraphicsImageRendererFormat.preferred()
        format.scale = 1
        let size = CGSize(width: max(image.size.width, 1), height: max(image.size.height, 1))
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in image.draw(in: CGRect(origin: .zero, size: size)) }.cgImage
    }

    static func make(_ image: UIImage) -> String? {
        guard image.size.width >= 60, let cg = cgImage(image) else { return nil }
        let side = 16
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        guard let context = CGContext(data: &pixels, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .medium
        context.draw(cg, in: CGRect(x: 0, y: 0, width: side, height: side))
        var lumas = [Double](), saturation = 0.0
        for i in 0..<(side * side) {
            let r = Double(pixels[i * 4]) / 255, g = Double(pixels[i * 4 + 1]) / 255, b = Double(pixels[i * 4 + 2]) / 255
            lumas.append(0.299 * r + 0.587 * g + 0.114 * b)
            saturation += max(r, g, b) - min(r, g, b)
        }
        let mean = lumas.reduce(0, +) / Double(lumas.count)
        let spread = sqrt(lumas.map { ($0 - mean) * ($0 - mean) }.reduce(0, +) / Double(lumas.count))
        saturation /= Double(side * side)
        if saturation < 0.05 && spread < 0.08 { return nil }
        // Coarse enough that re-encodes of the same cover match.
        let quantised = pixels.enumerated().filter { $0.offset % 4 != 3 }.map { String($0.element >> 5) }.joined()
        if #available(iOS 26.0, *) { return LockScreenArtwork.stableHash(quantised) }
        return quantised
    }
}
