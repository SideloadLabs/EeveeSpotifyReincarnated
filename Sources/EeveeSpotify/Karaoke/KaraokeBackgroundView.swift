import SwiftUI
import MetalKit

@available(iOS 15.0, *)
struct KaraokeBackgroundView: View {
    var trackId: String? = nil
    /// False for the mini card: one static blurred frame, no live renderer.
    var animated: Bool = true

    @Environment(\.scenePhase) private var scenePhase
    @State private var isPlaying = KaraokePlaybackTracker.shared.isPlaying()
    @State private var isLowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
    @State private var albumArtImage: UIImage?
    @State private var artFingerprint: [UInt8]?
    @State private var artRevision = 0
    @State private var refreshGeneration = 0
    @State private var colors: [Color] = KaraokeBackgroundView.placeholderColors

    private static let placeholderColors: [Color] = [
        Color(red: 0.07, green: 0.35, blue: 0.45),
        Color(red: 0.10, green: 0.55, blue: 0.40),
        Color(red: 0.05, green: 0.20, blue: 0.55),
    ]

    private static let metalRendererSupported: Bool = {
        guard let device = MTLCreateSystemDefaultDevice() else { return false }
        return KaraokeBackgroundRenderer(device: device) != nil
    }()

    var body: some View {
        Group {
            if let albumArtImage = albumArtImage,
               albumArtImage.size.width > 1, albumArtImage.size.height > 1 {
                if animated, KaraokeBackgroundRenderer.isAvailable {
                    if isLowPower {
                        ZStack {
                            // Static underlay: while the live renderer is paused there is still a proper blurred
                            // cover behind the lyrics instead of a black screen.
                            KaraokeDynamicBackground(albumArt: albumArtImage, animated: false)
                                .ignoresSafeArea()
                            KaraokeMetalBackgroundView(
                                albumArt: albumArtImage,
                                isActive: isPlaying && scenePhase == .active,
                                framesPerSecond: 15
                            )
                            .ignoresSafeArea()
                        }
                    } else {
                        // Normal mode: the original live 30 fps background.
                        KaraokeMetalBackgroundView(albumArt: albumArtImage, isActive: true, framesPerSecond: 30)
                            .ignoresSafeArea()
                    }
                } else {
                    KaraokeDynamicBackground(albumArt: albumArtImage, animated: animated && !isLowPower)
                        .ignoresSafeArea()
                }
            } else if animated {
                animatedGradientFallback
            } else {
                staticGradientFallback
            }
        }
        // A new artwork gets a fresh renderer (and a cross-fade) instead
        // of reusing the previous texture.
        .id(artRevision)
        .transition(.opacity)
        .animation(.easeInOut(duration: 0.6), value: artRevision)
        .onAppear { loadAlbumArt() }
        .onChange(of: trackId) { _ in refreshForNewTrack() }
        .onReceive(NotificationCenter.default.publisher(for: .eeveeKaraokePlaybackChanged)) { _ in
            isPlaying = KaraokePlaybackTracker.shared.isPlaying()
        }
        .onReceive(NotificationCenter.default.publisher(for: .eeveePowerStateChanged)) { _ in
            isLowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        }
    }

    private func refreshForNewTrack() {
        refreshGeneration += 1
        pollForNewArtwork(generation: refreshGeneration, attempt: 0)
    }

    /// Keeps looking after a new cover: skipping several songs, the first one to turn up may
    /// belong to a song in between.
    private func pollForNewArtwork(generation: Int, attempt: Int, changed: Bool = false) {
        guard generation == refreshGeneration else { return }
        let found: Bool
        if let image = AlbumArtLocator.currentAlbumArt(),
           let fingerprint = KaraokeBackgroundView.fingerprint(of: image),
           fingerprint != artFingerprint {
            apply(image, fingerprint: fingerprint)
            found = true
        } else {
            found = changed
        }
        guard attempt < 12 else {
            if !found { writeDebugLog("[Karaoke] background: artwork did not change after track switch") }
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            pollForNewArtwork(generation: generation, attempt: attempt + 1, changed: found)
        }
    }

    private func apply(_ image: UIImage, fingerprint: [UInt8]) {
        artFingerprint = fingerprint
        albumArtImage = image.preparingThumbnail(of: CGSize(width: 128, height: 128)) ?? image
        artRevision += 1
        extractColors(from: image)
    }

    /// A 8x8 RGBA thumbnail: cheap to compare, and any two different
    /// covers differ in it.
    private static func fingerprint(of image: UIImage) -> [UInt8]? {
        guard let cgImage = image.cgImage else { return nil }
        let side = 8
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress, width: side, height: side, bitsPerComponent: 8,
                bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            context.interpolationQuality = .low
            context.draw(cgImage, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        return drawn ? pixels : nil
    }

    private var animatedGradientFallback: some View {
        let interval = isLowPower ? 1.0 / 10.0 : 1.0 / 12.0
        let paused = isLowPower && (!isPlaying || scenePhase != .active)
        return TimelineView(.animation(minimumInterval: interval, paused: paused)) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate
            RadialGradient(
                colors: colors,
                center: animatedCenter(t: t),
                startRadius: 20,
                endRadius: 500
            )
            .ignoresSafeArea()
            .background(Color.black)
            .animation(.linear(duration: interval), value: t)
        }
    }

    private var staticGradientFallback: some View {
        RadialGradient(
            colors: colors,
            center: .center,
            startRadius: 20,
            endRadius: 500
        )
        .ignoresSafeArea()
        .background(Color.black)
    }

    private func loadAlbumArt() {
        guard let image = AlbumArtLocator.currentAlbumArt() else {
            writeDebugLog("[Karaoke] no album art view found — using placeholder gradient until it appears")
            refreshForNewTrack()
            return
        }
        artFingerprint = KaraokeBackgroundView.fingerprint(of: image)
        albumArtImage = image.preparingThumbnail(of: CGSize(width: 128, height: 128)) ?? image
        extractColors(from: image)
    }

    private func extractColors(from image: UIImage) {
        DispatchQueue.global(qos: .utility).async {
            let extracted = AlbumArtColorExtractor.dominantColors(from: image, count: 3)
            guard extracted.count >= 2 else {
                writeDebugLog("[Karaoke] album art color extraction returned too few colors (\(extracted.count)) — using placeholder gradient")
                return
            }
            let swiftUIColors = extracted.map { Color($0) }
            DispatchQueue.main.async {
                colors = swiftUIColors
            }
        }
    }

    private func animatedCenter(t: TimeInterval) -> UnitPoint {
        // Slow Lissajous-style drift so the gradient feels alive without
        // being distracting behind moving text.
        let x = 0.5 + 0.3 * sin(t * 0.13)
        let y = 0.5 + 0.3 * cos(t * 0.09)
        return UnitPoint(x: x, y: y)
    }
}
