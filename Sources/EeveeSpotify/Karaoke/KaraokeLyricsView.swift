import SwiftUI

@available(iOS 15.0, *)
struct KaraokeLyricsView: View {
    var onDismiss: () -> Void
    @StateObject private var model: KaraokeLyricsViewModel
    private let options = UserDefaults.karaokeOptions

    init(trackId: String?, lyrics: KaraokeLyricsDto, onDismiss: @escaping () -> Void) {
        self.onDismiss = onDismiss
        _model = StateObject(wrappedValue: KaraokeLyricsViewModel(trackId: trackId, lyrics: lyrics, onNoLyrics: onDismiss))
    }

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .topTrailing) {
                if KaraokeGlass.isEnabled {
                    KaraokeGlassBackground().ignoresSafeArea()
                } else {
                    KaraokeBackgroundView()
                }
                if let lyrics = model.lyrics {
                    content(lyrics: lyrics, layouts: model.layouts, screenWidth: geo.size.width)
                        // A new song starts from its own scroll position and state.
                        .id(model.trackId)
                }
                closeButton
                if model.lyrics != nil, UserDefaults.lyricsTimingEnabled {
                    timingOffsetControls
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    private func content(lyrics: KaraokeLyricsDto, layouts: [KaraokeLineLayout], screenWidth: CGFloat) -> some View {
        TimelineView(.periodic(from: .now, by: 1.0 / 30.0)) { _ in
            // The user's timing correction shifts the position this view
            // compares line timestamps against, instead of rewriting the
            // stored lyrics: a positive offset therefore shows every line
            // later, and overlay adjustments take effect on the next frame.
            let currentMs = KaraokePlaybackTracker.shared.currentPositionMs() - model.timingOffsetMs

            KaraokeScrollingLines(
                lyrics: lyrics,
                layouts: layouts,
                options: options,
                currentMs: currentMs,
                activeLineIndex: activeLineIndex(in: lyrics, at: currentMs),
                screenWidth: screenWidth
            )
        }
    }

    private func activeLineIndex(in lyrics: KaraokeLyricsDto, at currentMs: Int) -> Int? {
        guard !lyrics.lines.isEmpty else { return nil }
        for (index, line) in lyrics.lines.enumerated().reversed() {
            if currentMs >= line.startMs {
                return index
            }
        }
        return nil
    }

    /// Per-track lyrics timing correction: step the current song's lyrics
    /// ±0.1 s at a time while watching them, or clear the song's own value.
    /// The label shows the correction in effect (global + this track's).
    @ViewBuilder private var timingOffsetControls: some View {
        if model.trackId != nil {
            VStack {
                Spacer()

                HStack(spacing: 14) {
                    Button { model.adjustTimingOffset(by: -100) } label: {
                        Text("−0.1s")
                    }

                    Text(LyricsTimingOffsets.format(model.timingOffsetMs))
                        .frame(minWidth: 52)

                    Button { model.adjustTimingOffset(by: 100) } label: {
                        Text("+0.1s")
                    }

                    if model.trackTimingOffsetMs != 0 {
                        Button { model.resetTimingOffset() } label: {
                            Image(systemName: "arrow.counterclockwise")
                        }
                    }
                }
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(.white.opacity(0.9))
                .padding(.horizontal, 16)
                .padding(.vertical, 9)
                .background(Capsule().fill(Color.white.opacity(0.12)))
                .padding(.bottom, 34)
            }
        }
    }

    @ViewBuilder private var closeButtonBackground: some View {
        if KaraokeGlass.isEnabled {
            KaraokeGlassCapsule()
        } else {
            Circle().fill(Color.white.opacity(0.12))
        }
    }

    private var closeButton: some View {
        Button(action: onDismiss) {
            Image(systemName: "chevron.down")
                .font(.system(size: 18, weight: .semibold))
                .foregroundColor(.white.opacity(0.85))
                .padding(14)
                .background(closeButtonBackground)
        }
        .padding(.top, 50)
        .padding(.trailing, 20)
    }
}

@available(iOS 15.0, *)
private struct KaraokeScrollingLines: View {
    let lyrics: KaraokeLyricsDto
    let layouts: [KaraokeLineLayout]
    let options: KaraokeOptions
    let currentMs: Int
    let activeLineIndex: Int?
    let screenWidth: CGFloat

    private let horizontalPadding: CGFloat = 24

    private func lineMs(for index: Int) -> Int {
        guard let active = activeLineIndex else { return -1 }
        if index == active { return currentMs }
        return index < active ? Int.max / 2 : -1
    }

    var body: some View {
        let alignment = options.textAlignment.horizontalAlignment
        let flip: CGFloat = options.reversedDirection ? -1 : 1

        ScrollViewReader { proxy in
            ScrollView(showsIndicators: false) {
                // Lazy: only the rows near the screen are built, instead of every line of the song.
                LazyVStack(alignment: alignment, spacing: 28) {
                    Spacer().frame(height: 80)

                    ForEach(Array(layouts.enumerated()), id: \.offset) { index, layout in
                        KaraokeLineView(
                            layout: layout,
                            // Only the line being sung needs the live position. The others get a constant
                            // (before / after the whole line), so SwiftUI sees unchanged input and does not
                            // redraw them on every frame.
                            currentMs: lineMs(for: index),

                            isActiveLine: index == activeLineIndex,
                            availableWidth: max(0, screenWidth - horizontalPadding * 2),
                            alignment: alignment,
                            distance: activeLineIndex.map { abs(index - $0) } ?? index
                        )
                        .id(index)
                        .padding(.horizontal, horizontalPadding)
                        .scaleEffect(x: 1, y: flip)
                    }

                    KaraokeCreditsFooterView(lyrics: lyrics)
                        .scaleEffect(x: 1, y: flip)

                    Spacer().frame(height: 200)
                }
                .frame(maxWidth: .infinity)
            }
            .onAppear {
                guard let activeLineIndex = activeLineIndex, activeLineIndex < lyrics.lines.count else { return }
                proxy.scrollTo(activeLineIndex, anchor: .center)
            }
            .onChange(of: activeLineIndex) { newIndex in
                guard let newIndex = newIndex, newIndex < lyrics.lines.count else { return }
                if options.lyricsAnimation {
                    // Springy line scroll with a slight overshoot,
                    // Apple Music-style; the anchor stays centered
                    // so the current line lands mid-screen.
                    withAnimation(.spring(response: 0.55, dampingFraction: 0.82)) {
                        proxy.scrollTo(newIndex, anchor: .center)
                    }
                } else {
                    // Single-curve stand-in for SpicyLyrics' overshoot scroll.
                    withAnimation(.timingCurve(0.3, 1.4, 0.7, 1.0, duration: 0.8)) {
                        proxy.scrollTo(newIndex, anchor: .center)
                    }
                }
            }
            // Flip the list and counter-flip rows; y-only so leading/trailing alignment isn't mirrored.
            .scaleEffect(x: 1, y: flip)
        }
        .environment(\.layoutDirection, lyrics.isRTL ? .rightToLeft : .leftToRight)
    }
}
