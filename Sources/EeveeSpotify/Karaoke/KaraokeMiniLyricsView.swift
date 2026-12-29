import SwiftUI

/// Compact word-synced lyrics shown in place of Spotify's lyrics card
/// under the player
@available(iOS 15.0, *)
struct KaraokeMiniLyricsView: View {
    private final class LayoutCache {
        var trackId: String?
        var written = -1
        var layouts: [KaraokeLineLayout] = []
    }

    @State private var cache = LayoutCache()

    var body: some View {
        GeometryReader { geo in
            TimelineView(.periodic(from: .now, by: 1.0 / 30.0)) { _ in
                content(width: geo.size.width)
            }
        }
    }

    @ViewBuilder
    private func content(width: CGFloat) -> some View {
        // Read before the lyrics, so lyrics stored in between are picked up on the next frame.
        let written = KaraokeLyricsStore.shared.mark()
        if let trackId = KaraokePlaybackTracker.shared.currentTrackId(),
           let lyrics = KaraokeLyricsStore.shared.lyrics(forTrackId: trackId),
           !lyrics.lines.isEmpty {
            let layouts = layouts(for: trackId, lyrics: lyrics, written: written)
            let offset = UserDefaults.lyricsTimingEnabled
                ? UserDefaults.lyricsTimingOffsets.effectiveMs(forTrackId: trackId) : 0
            let currentMs = KaraokePlaybackTracker.shared.currentPositionMs() - offset
            let active = lyrics.lines.lastIndex { !$0.isBackground && currentMs >= $0.startMs }
            let first = active ?? (lyrics.lines.firstIndex { !$0.isBackground } ?? 0)
            let shown = (first..<layouts.count).filter { !lyrics.lines[$0].isBackground }.prefix(8)
            let padding: CGFloat = 16
            let scale: CGFloat = 0.74
            let lineWidth = max(0, width - padding * 2) / scale

            VStack(alignment: .leading, spacing: 14) {
                ForEach(Array(shown), id: \.self) { index in
                    KaraokeLineView(
                        layout: layouts[index],
                        currentMs: index == active ? currentMs : -1,
                        isActiveLine: index == active,
                        availableWidth: lineWidth,
                        alignment: .leading,
                        blursInactive: false
                    )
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
            .environment(\.layoutDirection, lyrics.isRTL ? .rightToLeft : .leftToRight)
        } else {
            Color.clear
        }
    }

    private func layouts(for trackId: String, lyrics: KaraokeLyricsDto, written: Int) -> [KaraokeLineLayout] {
        // Better lyrics for the same song often have the same number of lines.
        if cache.trackId == trackId, cache.written == written, cache.layouts.count == lyrics.lines.count {
            return cache.layouts
        }
        let songIsRTL = lyrics.isRTL
        let built = lyrics.lines.map { line in
            KaraokeLineLayout(words: line.words, isRTL: line.strongDirection.map { $0 == .rightToLeft } ?? songIsRTL)
        }
        cache.trackId = trackId
        cache.written = written
        cache.layouts = built
        return built
    }
}

@available(iOS 15.0, *)
struct KaraokeMiniBackdrop: View {
    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            KaraokeBackgroundView(trackId: KaraokePlaybackTracker.shared.currentTrackId())
        }
    }
}
