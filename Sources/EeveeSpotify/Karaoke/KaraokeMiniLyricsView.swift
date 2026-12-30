import SwiftUI

/// Compact word-synced lyrics shown in place of Spotify's lyrics card
/// under the player
@available(iOS 15.0, *)
struct KaraokeMiniLyricsView: View {
    private final class LayoutCache {
        var trackId: String?
        var written = -1
        var options: KaraokeOptions?
        var layouts: [KaraokeLineLayout] = []
        var plan: KaraokePlaybackPlan?
        var version = 0
    }

    private struct RenderState {
        let layouts: [KaraokeLineLayout]
        let plan: KaraokePlaybackPlan
        let version: Int
    }

    @State private var cache = LayoutCache()
    @State private var style = KaraokeRenderStyle.current

    var body: some View {
        GeometryReader { geo in
            KaraokeFrameTicker { currentMs, smoothsProgress in
                content(width: geo.size.width, currentMs: currentMs, style: style, smoothsProgress: smoothsProgress)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .eeveeKaraokeOptionsChanged)) { _ in
            style = .current
        }
    }

    @ViewBuilder
    private func content(width: CGFloat, currentMs: Int, style: KaraokeRenderStyle, smoothsProgress: Bool) -> some View {
        // Read before the lyrics, so lyrics stored in between are picked up on the next frame.
        let written = KaraokeLyricsStore.shared.mark()
        if let trackId = KaraokePlaybackTracker.shared.currentTrackId(),
           let lyrics = KaraokeLyricsStore.shared.lyrics(forTrackId: trackId),
           !lyrics.lines.isEmpty,
           let rendered = renderState(for: trackId, lyrics: lyrics, written: written, style: style) {
            let plan = rendered.plan
            let offset = UserDefaults.lyricsTimingEnabled
                ? UserDefaults.lyricsTimingOffsets.effectiveMs(forTrackId: trackId) : 0
            let adjustedMs = currentMs - offset
            let active = plan.activeLineIndex(at: adjustedMs)
            let first = active ?? plan.firstLeadIndex
            let shown = (first..<plan.lines.count).filter { !plan.lines[$0].isBackground }.prefix(8)
            let padding: CGFloat = 16
            let scale: CGFloat = 0.74
            let lineWidth = max(0, width - padding * 2) / scale

            VStack(alignment: .leading, spacing: 14) {
                ForEach(Array(shown), id: \.self) { index in
                    KaraokeLineView(
                        layout: rendered.layouts[index],
                        currentMs: plan.lineMs(for: index, at: adjustedMs, activeLineIndex: active),
                        isActiveLine: index == active || plan.isStillSung(index, at: adjustedMs),
                        availableWidth: lineWidth,
                        alignment: .leading,
                        lineVersion: rendered.version,
                        colors: style.colors,
                        blurRadius: style.blurRadius,
                        isBackground: plan.lines[index].isBackground,
                        blursInactive: false,
                        smoothsProgress: smoothsProgress
                    )
                    .equatable()
                    .transition(.asymmetric(
                        insertion: .move(edge: .bottom).combined(with: .opacity),
                        removal: .move(edge: .top).combined(with: .opacity)
                    ))
                }
            }
            .frame(width: lineWidth, alignment: .leading)
            .scaleEffect(scale, anchor: .topLeading)
            .padding(.horizontal, padding)
            .padding(.top, 8)
            .frame(width: width, alignment: .topLeading)
            .frame(maxHeight: .infinity, alignment: .top)
            .animation(.spring(response: 0.5, dampingFraction: 0.9), value: first)
            .clipped()
            .environment(\.layoutDirection, plan.isRTL ? .rightToLeft : .leftToRight)
        } else {
            Color.clear
        }
    }

    private func renderState(
        for trackId: String,
        lyrics: KaraokeLyricsDto,
        written: Int,
        style: KaraokeRenderStyle
    ) -> RenderState? {
        // Better lyrics for the same song often have the same number of lines.
        if cache.trackId == trackId, cache.written == written, cache.options == style.options,
           let plan = cache.plan, cache.layouts.count == lyrics.lines.count {
            return RenderState(layouts: cache.layouts, plan: plan, version: cache.version)
        }
        let songIsRTL = lyrics.isRTL
        let built = lyrics.lines.map { line in
            KaraokeLineLayout(
                words: line.words,
                isRTL: line.strongDirection.map { $0 == .rightToLeft } ?? songIsRTL
            )
        }
        let plan = KaraokePlaybackPlan(lyrics: lyrics, options: style.options)
        cache.trackId = trackId
        cache.written = written
        cache.options = style.options
        cache.layouts = built
        cache.plan = plan
        cache.version += 1
        return RenderState(layouts: built, plan: plan, version: cache.version)
    }
}

@available(iOS 15.0, *)
struct KaraokeMiniBackdrop: View {
    @State private var trackId: String? = KaraokePlaybackTracker.shared.currentTrackId()
    @State private var isLowPower = ProcessInfo.processInfo.isLowPowerModeEnabled

    var body: some View {
        // Low Power Mode uses one static blurred frame. Normal mode keeps the animated background.
        KaraokeBackgroundView(trackId: trackId, animated: !isLowPower)
            .onReceive(NotificationCenter.default.publisher(for: .eeveeKaraokeLyricsChanged)) { _ in
                trackId = KaraokePlaybackTracker.shared.currentTrackId()
            }
            .onReceive(NotificationCenter.default.publisher(for: .eeveePowerStateChanged)) { _ in
                isLowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
            }
    }
}
