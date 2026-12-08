import MetalKit
import QuartzCore
import SwiftUI
import UIKit

/// The flowing album-art backdrop (KaraokeBackgroundShader.metal, a port of Kawarp as
/// Spicy Lyrics uses it). Everything heavy happens off the main thread: the art is blurred
/// once per song on a background queue, and one render thread with one display link
/// draws every visible backdrop at 30 fps into a small drawable that Core Animation
/// scales up (the picture is only soft color, so resolution is not visible).
final class KawarpEngine {
    static let shared: KawarpEngine? = KawarpEngine()

    static let blurSize = 128
    static let blurPasses = 8

    let device: MTLDevice
    let queue: MTLCommandQueue
    let blurPipeline: MTLRenderPipelineState
    let framePipeline: MTLRenderPipelineState

    private init?() {
        let start = CFAbsoluteTimeGetCurrent()
        // Staged by the Makefile next to the dylib (see KARAOKE_SHADER_LIB).
        let metallibPath = "/Library/MobileSubstrate/DynamicLibraries/KaraokeBackgroundShader.metallib"
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue(),
              let library = try? device.makeLibrary(URL: URL(fileURLWithPath: metallibPath)) else {
            writeDebugLog("[Backdrop] no Metal device or shader library at \(metallibPath) — static backdrops are used")
            return nil
        }
        do {
            func pipeline(_ fragment: String) throws -> MTLRenderPipelineState {
                let descriptor = MTLRenderPipelineDescriptor()
                descriptor.vertexFunction = library.makeFunction(name: "karaoke_bg_vertex")
                descriptor.fragmentFunction = library.makeFunction(name: fragment)
                descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
                return try device.makeRenderPipelineState(descriptor: descriptor)
            }
            blurPipeline = try pipeline("kawarp_blur")
            framePipeline = try pipeline("karaoke_bg_fragment")
        } catch {
            writeDebugLog("[Backdrop] shader failed: \(error)")
            return nil
        }
        self.device = device
        self.queue = queue
        writeDebugLog("[Backdrop] Kawarp shader ready in \(Int((CFAbsoluteTimeGetCurrent() - start) * 1000)) ms")
    }

    /// Builds the pipelines off the main thread ahead of the first backdrop.
    static func warmUp() {
        DispatchQueue.global(qos: .utility).async { _ = shared }
    }

    // MARK: Blur, once per picture

    private func texture(_ size: Int, renderTarget: Bool) -> MTLTexture? {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: size, height: size, mipmapped: false)
        descriptor.usage = renderTarget ? [.shaderRead, .renderTarget] : [.shaderRead]
        descriptor.storageMode = .private
        if !renderTarget { descriptor.storageMode = .shared }
        return device.makeTexture(descriptor: descriptor)
    }

    /// The picture at 128 px, Kawase-blurred like Kawarp's blurSourceInto. Call off the main thread.
    func blurred(_ image: UIImage) -> MTLTexture? {
        guard let cgImage = image.cgImage else { return nil }
        let size = Self.blurSize
        var pixels = [UInt8](repeating: 0, count: size * size * 4)
        let drawn: Bool = pixels.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(
                data: buffer.baseAddress, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
            ) else { return false }
            context.interpolationQuality = .high
            context.draw(cgImage, in: CGRect(x: 0, y: 0, width: size, height: size))
            return true
        }
        guard drawn, let source = texture(size, renderTarget: false),
              var read = texture(size, renderTarget: true), var write = texture(size, renderTarget: true),
              let commands = queue.makeCommandBuffer() else { return nil }
        source.replace(region: MTLRegionMake2D(0, 0, size, size), mipmapLevel: 0, withBytes: pixels, bytesPerRow: size * 4)

        func pass(from input: MTLTexture, into output: MTLTexture, offset: Float) {
            let descriptor = MTLRenderPassDescriptor()
            descriptor.colorAttachments[0].texture = output
            descriptor.colorAttachments[0].loadAction = .dontCare
            descriptor.colorAttachments[0].storeAction = .store
            guard let encoder = commands.makeRenderCommandEncoder(descriptor: descriptor) else { return }
            var params = KawarpBlurParams(resolution: SIMD2(Float(size), Float(size)), offset: offset)
            encoder.setRenderPipelineState(blurPipeline)
            encoder.setFragmentTexture(input, index: 0)
            encoder.setFragmentBytes(&params, length: MemoryLayout<KawarpBlurParams>.stride, index: 0)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
            encoder.endEncoding()
        }
        pass(from: source, into: read, offset: 0)
        for index in 0..<Self.blurPasses {
            pass(from: read, into: write, offset: Float(index) + 0.5)
            swap(&read, &write)
        }
        commands.commit()
        commands.waitUntilCompleted()
        return commands.status == .completed ? read : nil
    }

    // MARK: Clock

    /// One flow clock for every backdrop (player and lyrics view), so opening the lyrics
    /// continues the same motion. Advanced once per display-link tick, on the render thread.
    private(set) var time: Double = Double.random(in: 0...200)
    private var rate: Double = 1
    var isPlaying = true

    func advance(by dt: Double) {
        // Flows while music plays, drifts while paused (Spicy Lyrics' paused speed), eased.
        let target = isPlaying ? 1.8 : 0.1
        rate += (target - rate) * min(1, dt / 0.6)
        time += dt * rate
    }
}

struct KawarpBlurParams {
    var resolution: SIMD2<Float>
    var offset: Float
}

/// Mirrors KawarpFrameParams in the shader.
struct KawarpFrameParams {
    var time: Float
    var blend: Float
    var intensity: Float = 1
    var saturation: Float = 1.5
    var cssSaturate: Float = 2.5
    var cssBrightness: Float = 0.65
    var dithering: Float = 0.008
    var pad: Float = 0
    var resolution: SIMD2<Float>
}

/// The render thread: one display link, drawing every registered backdrop each tick.
final class KawarpRenderLoop: NSObject {
    static let shared = KawarpRenderLoop()

    private let lock = NSLock()
    private let views = NSHashTable<FlowingArtView>.weakObjects()
    private var link: CADisplayLink?
    private var lastTick: CFTimeInterval = 0
    private var ticks = 0

    private override init() {
        super.init()
        let thread = Thread { [weak self] in
            guard let self else { return }
            let link = CADisplayLink(target: WeakTarget(self), selector: #selector(WeakTarget.tick(_:)))
            if #available(iOS 15.0, *) {
                link.preferredFrameRateRange = CAFrameRateRange(minimum: 24, maximum: 30, preferred: 30)
            } else {
                link.preferredFramesPerSecond = 30
            }
            link.isPaused = true
            link.add(to: .current, forMode: .common)
            self.lock.lock()
            self.link = link
            let waiting = self.views.count > 0
            self.lock.unlock()
            link.isPaused = !waiting
            RunLoop.current.run()
        }
        thread.name = "eevee.kawarp"
        thread.qualityOfService = .userInitiated
        thread.start()
    }

    func register(_ view: FlowingArtView) {
        lock.lock()
        views.add(view)
        let link = self.link
        lock.unlock()
        link?.isPaused = false
    }

    func unregister(_ view: FlowingArtView) {
        lock.lock()
        views.remove(view)
        let idle = views.count == 0
        let link = self.link
        lock.unlock()
        if idle { link?.isPaused = true }
    }

    fileprivate func tick(_ link: CADisplayLink) {
        guard let engine = KawarpEngine.shared else { return }
        let now = CACurrentMediaTime()
        let dt = lastTick == 0 ? 0 : min(0.1, max(0, now - lastTick))
        lastTick = now
        engine.advance(by: dt)
        ticks += 1
        if ticks % 15 == 0 {
            // The player is read on the main thread; the answer is used from the next frame.
            DispatchQueue.main.async { engine.isPlaying = KaraokePlaybackTracker.shared.isPlaying() }
        }
        lock.lock()
        let targets = views.allObjects
        lock.unlock()
        if targets.isEmpty {
            link.isPaused = true
            lastTick = 0
            return
        }
        for view in targets { view.render(engine: engine, now: now) }
    }

    /// CADisplayLink retains its target; this keeps the loop itself free.
    private final class WeakTarget: NSObject {
        weak var loop: KawarpRenderLoop?
        init(_ loop: KawarpRenderLoop) { self.loop = loop }
        @objc func tick(_ link: CADisplayLink) { loop?.tick(link) }
    }
}

/// The flowing album-art backdrop as a plain UIView, for the player and the lyrics view.
/// Draws only while on screen.
final class FlowingArtView: UIView {
    override class var layerClass: AnyClass { CAMetalLayer.self }
    private var metalLayer: CAMetalLayer { layer as! CAMetalLayer }

    /// Whether this device can draw it; when false, callers keep their static backdrop.
    static var isSupported: Bool { KawarpEngine.shared != nil }

    /// Drawable pixels per point: a quarter of a 2x screen, enough for soft color fields.
    private static let resolution: CGFloat = 0.5
    private static let fadeDuration: CFTimeInterval = 0.8
    private static let blurQueue = DispatchQueue(label: "eevee.kawarp.blur", qos: .userInitiated)

    private let stateLock = NSLock()
    private var previous: MTLTexture?
    private var current: MTLTexture?
    private var fadeStart: CFTimeInterval = 0
    private var pixelSize = CGSize(width: 1, height: 1)
    private weak var image: UIImage?
    private var generation = 0
    private var registered = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = .black
        isOpaque = true
        metalLayer.device = KawarpEngine.shared?.device
        metalLayer.pixelFormat = .bgra8Unorm
        metalLayer.framebufferOnly = true
        metalLayer.isOpaque = true
        metalLayer.presentsWithTransaction = false
        metalLayer.allowsNextDrawableTimeout = true
        metalLayer.maximumDrawableCount = 3
        metalLayer.contentsGravity = .resize
        metalLayer.magnificationFilter = .linear
    }

    required init?(coder: NSCoder) { nil }

    /// A new picture is blurred off the main thread, then cross-fades in; the same one is ignored.
    func show(_ picture: UIImage?) {
        guard let picture, picture !== image, picture.size.width > 1, let engine = KawarpEngine.shared else { return }
        image = picture
        generation += 1
        let ticket = generation
        Self.blurQueue.async { [weak self] in
            guard let texture = engine.blurred(picture) else { return }
            DispatchQueue.main.async {
                guard let self, ticket == self.generation else { return }
                self.stateLock.lock()
                if self.current == nil {
                    self.previous = texture
                    self.current = texture
                    self.fadeStart = 0
                } else {
                    self.previous = self.current
                    self.current = texture
                    self.fadeStart = CACurrentMediaTime()
                }
                self.stateLock.unlock()
                self.updateRegistration()
            }
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let size = CGSize(width: max(1, (bounds.width * Self.resolution).rounded()),
                          height: max(1, (bounds.height * Self.resolution).rounded()))
        stateLock.lock()
        pixelSize = size
        stateLock.unlock()
        updateRegistration()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        updateRegistration()
    }

    override var isHidden: Bool { didSet { updateRegistration() } }

    deinit { KawarpRenderLoop.shared.unregister(self) }

    private func updateRegistration() {
        stateLock.lock()
        let hasArt = current != nil
        stateLock.unlock()
        let visible = window != nil && !isHidden && hasArt && bounds.width > 0
        guard visible != registered else { return }
        registered = visible
        if visible { KawarpRenderLoop.shared.register(self) } else { KawarpRenderLoop.shared.unregister(self) }
    }

    /// Called on the render thread.
    fileprivate func render(engine: KawarpEngine, now: CFTimeInterval) {
        stateLock.lock()
        let previous = self.previous, current = self.current, fadeStart = self.fadeStart, size = pixelSize
        stateLock.unlock()
        guard let previous, let current else { return }
        if metalLayer.drawableSize != size { metalLayer.drawableSize = size }
        guard let drawable = metalLayer.nextDrawable(), let commands = engine.queue.makeCommandBuffer() else { return }

        let descriptor = MTLRenderPassDescriptor()
        descriptor.colorAttachments[0].texture = drawable.texture
        descriptor.colorAttachments[0].loadAction = .dontCare
        descriptor.colorAttachments[0].storeAction = .store
        guard let encoder = commands.makeRenderCommandEncoder(descriptor: descriptor) else { return }
        let progress = fadeStart == 0 ? 1 : min(1, (now - fadeStart) / Self.fadeDuration)
        var params = KawarpFrameParams(
            time: Float(engine.time),
            blend: Float(0.5 - 0.5 * cos(progress * .pi)),
            resolution: SIMD2(Float(size.width), Float(size.height))
        )
        encoder.setRenderPipelineState(engine.framePipeline)
        encoder.setFragmentTexture(previous, index: 0)
        encoder.setFragmentTexture(current, index: 1)
        encoder.setFragmentBytes(&params, length: MemoryLayout<KawarpFrameParams>.stride, index: 0)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        encoder.endEncoding()
        commands.present(drawable)
        commands.commit()
    }
}

struct KaraokeMetalBackgroundView: UIViewRepresentable {
    let albumArt: UIImage

    func makeUIView(context: Context) -> FlowingArtView {
        let view = FlowingArtView()
        view.show(albumArt)
        return view
    }

    func updateUIView(_ view: FlowingArtView, context: Context) {
        // Same image: nothing to do. A new song's art fades in.
        view.show(albumArt)
    }
}
