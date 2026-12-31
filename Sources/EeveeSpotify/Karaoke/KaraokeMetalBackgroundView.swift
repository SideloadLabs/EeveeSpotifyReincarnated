import SwiftUI
import MetalKit
import CoreImage

/// Renders the album-art domain-warp background using the Metal shader in KaraokeBackgroundShader.metal — the
/// native equivalent of the real extension's Kawarp (WebGL Kawase blur + simplex domain warp).
final class KaraokeBackgroundRenderer: NSObject, MTKViewDelegate {
    private let device: MTLDevice
    private let commandQueue: MTLCommandQueue
    private let pipelineState: MTLRenderPipelineState
    private var albumTexture: MTLTexture?
    private let startTime = CACurrentMediaTime()

    var warpIntensity: Float = 0.8
    private var artwork: UIImage?
    private var blur = -1.0
    private static let imageContext = CIContext(options: [.cacheIntermediates: false])

    static let isAvailable: Bool = {
        guard let device = MTLCreateSystemDefaultDevice() else { return false }
        return KaraokeBackgroundRenderer(device: device) != nil
    }()

    private static let shaderSource = """
    #include <metal_stdlib>
    using namespace metal;

    struct VertexOut { float4 position [[position]]; float2 uv; };

    vertex VertexOut karaoke_bg_vertex(uint vertexID [[vertex_id]]) {
        float2 positions[4] = { float2(-1, -1), float2(1, -1), float2(-1, 1), float2(1, 1) };
        VertexOut out;
        float2 p = positions[vertexID];
        out.position = float4(p, 0, 1);
        out.uv = float2((p.x + 1) * 0.5, 1.0 - (p.y + 1) * 0.5);
        return out;
    }

    float2 hash22(float2 p) {
        float n = sin(dot(p, float2(41.3, 289.1)));
        return fract(float2(262144.0, 32768.0) * n) * 2.0 - 1.0;
    }

    float valueNoise(float2 p) {
        float2 i = floor(p);
        float2 f = fract(p);
        float2 u = f * f * (3.0 - 2.0 * f);
        float a = dot(hash22(i), f);
        float b = dot(hash22(i + float2(1, 0)), f - float2(1, 0));
        float c = dot(hash22(i + float2(0, 1)), f - float2(0, 1));
        float d = dot(hash22(i + float2(1, 1)), f - float2(1, 1));
        return mix(mix(a, b, u.x), mix(c, d, u.x), u.y);
    }

    float2 swirl(float2 uv, float angle) {
        float2 p = uv - 0.5;
        float turn = angle + length(p) * 2.2;
        float s = sin(turn), c = cos(turn);
        return float2(c * p.x - s * p.y, s * p.x + c * p.y) * 0.85 + 0.5;
    }

    struct KaraokeBgParams { float time; float warpIntensity; float blurRadius; };

    fragment float4 karaoke_bg_fragment(
        VertexOut in [[stage_in]],
        texture2d<float> albumArt [[texture(0)]],
        constant KaraokeBgParams &params [[buffer(0)]]
    ) {
        constexpr sampler s(coord::normalized, address::mirrored_repeat, filter::linear);
        float t = params.time;
        float2 warp = in.uv * 2.0 + float2(t * 0.11, -t * 0.08);
        float2 offset = float2(
            valueNoise(warp),
            valueNoise(warp + float2(7.3, 2.1) - t * 0.06)
        ) * params.warpIntensity * 0.45;
        float2 uv = in.uv + offset;
        float2 sampleUV = clamp(uv, 0.0, 1.0);
        float4 first = albumArt.sample(s, swirl(uv, t * 0.12));
        float4 second = albumArt.sample(s, swirl(uv.yx * 1.3 + 0.2, -t * 0.09));
        float blend = 0.5 + 0.5 * valueNoise(uv * 1.6 + t * 0.07);
        float4 color = mix(first, second, clamp(blend, 0.0, 1.0));
        // The album texture is already blurred once by Core Image; the extra tap blur is only needed
        // when the caller passes a non-zero radius.
        if (params.blurRadius > 0.0001) {
            float4 blurred = float4(0.0);
            const int taps = 8;
            for (int i = 0; i < taps; i++) {
                float angle = (float(i) / float(taps)) * 6.28318;
                float2 tapOffset = float2(cos(angle), sin(angle)) * params.blurRadius;
                blurred += albumArt.sample(s, sampleUV + tapOffset);
            }
            color = blurred / float(taps);
        }
        return float4(color.rgb * 0.62, 1.0);
    }
    """

    init?(device: MTLDevice) {
        self.device = device
        guard let queue = device.makeCommandQueue() else { return nil }
        self.commandQueue = queue

        guard let library = try? device.makeLibrary(source: Self.shaderSource, options: nil),
              let vertexFn = library.makeFunction(name: "karaoke_bg_vertex"),
              let fragmentFn = library.makeFunction(name: "karaoke_bg_fragment") else {
            writeDebugLog("[Karaoke] Metal background shader did not compile, using the layer background")
            return nil
        }

        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = vertexFn
        descriptor.fragmentFunction = fragmentFn
        descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm

        guard let pipeline = try? device.makeRenderPipelineState(descriptor: descriptor) else {
            writeDebugLog("[Karaoke] Metal pipeline state creation failed — falling back to placeholder background")
            return nil
        }
        self.pipelineState = pipeline
        super.init()
    }

    func setAlbumArt(_ image: UIImage) {
        let wanted = 2 + UserDefaults.karaokeOptions.blurIntensity * 3.5
        guard image !== artwork || wanted != blur, let source = image.cgImage else { return }
        artwork = image
        blur = wanted
        let input = CIImage(cgImage: source)
        let scale = 96 / max(input.extent.width, 1)
        let small = input.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let softened = small.clampedToExtent()
            .applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 1.6])
            .applyingGaussianBlur(sigma: wanted)
            .cropped(to: small.extent)
        guard let cgImage = Self.imageContext.createCGImage(softened, from: small.extent) else { return }
        let loader = MTKTextureLoader(device: device)
        albumTexture = try? loader.newTexture(cgImage: cgImage, options: [
            .SRGB: false,
            .textureUsage: NSNumber(value: MTLTextureUsage.shaderRead.rawValue),
        ])
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        guard let albumTexture = albumTexture,
              let drawable = view.currentDrawable,
              let descriptor = view.currentRenderPassDescriptor,
              let commandBuffer = commandQueue.makeCommandBuffer(),
              let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: descriptor) else {
            return
        }

        var params = KaraokeBgParamsMirror(
            time: Float(CACurrentMediaTime() - startTime),
            warpIntensity: warpIntensity,
            blurRadius: 0
        )

        encoder.setRenderPipelineState(pipelineState)
        encoder.setFragmentTexture(albumTexture, index: 0)
        encoder.setFragmentBytes(&params, length: MemoryLayout<KaraokeBgParamsMirror>.stride, index: 0)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        encoder.endEncoding()

        commandBuffer.present(drawable)
        commandBuffer.commit()
    }
}

/// Mirrors the Metal shader's KaraokeBgParams struct layout exactly — field order and types must match the
/// .metal file's struct for setFragmentBytes to interpret the raw bytes correctly.
private struct KaraokeBgParamsMirror {
    var time: Float
    var warpIntensity: Float
    var blurRadius: Float
}

/// SwiftUI wrapper around the MTKView + renderer.
struct KaraokeMetalBackgroundView: UIViewRepresentable {
    let albumArt: UIImage
    var isActive: Bool = true
    var framesPerSecond: Int = 15

    func makeUIView(context: Context) -> MTKView {
        let view = MTKView()
        view.contentScaleFactor = 0.35
        view.isUserInteractionEnabled = false
        view.isOpaque = false
        view.backgroundColor = .clear
        view.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        view.preferredFramesPerSecond = max(1, framesPerSecond)
        view.enableSetNeedsDisplay = false
        view.isPaused = !isActive

        guard let device = MTLCreateSystemDefaultDevice() else {
            writeDebugLog("[Karaoke] Metal not available on this device — placeholder gradient should be used instead")
            return view
        }
        view.device = device

        if let renderer = KaraokeBackgroundRenderer(device: device) {
            renderer.setAlbumArt(albumArt)
            view.delegate = renderer
            context.coordinator.renderer = renderer
        }
        return view
    }

    func updateUIView(_ uiView: MTKView, context: Context) {
        context.coordinator.renderer?.setAlbumArt(albumArt)
        let fps = max(1, framesPerSecond)
        if uiView.preferredFramesPerSecond != fps { uiView.preferredFramesPerSecond = fps }
        let paused = !isActive
        if uiView.isPaused != paused { uiView.isPaused = paused }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator {
        var renderer: KaraokeBackgroundRenderer?
    }
}
