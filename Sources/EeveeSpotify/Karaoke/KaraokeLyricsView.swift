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
                    KaraokeBackgroundView(trackId: model.trackId)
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
        for (index, line) in lyrics.lines.enumerated().reversed() where !line.isBackground {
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
        if lyrics.lines.indices.contains(index), lyrics.lines[index].isBackground {
            let line = lyrics.lines[index]
            if currentMs >= line.startMs && currentMs <= line.endMs { return currentMs }
            return currentMs > line.endMs ? Int.max / 2 : -1
        }
        guard let active = activeLineIndex else { return -1 }
        if index == active || isStillSung(index) { return currentMs }
        return index < active ? Int.max / 2 : -1
    }

    /// A backing vocal, or a line that goes on after the next one starts (two singers).
    private func isStillSung(_ index: Int) -> Bool {
        guard lyrics.lines.indices.contains(index) else { return false }
        let line = lyrics.lines[index]
        return currentMs >= line.startMs && (line.isBackground ? currentMs <= line.endMs : currentMs < line.endMs)
    }

    /// The sung line before the gap after `index`: backing vocals never become the active line.
    private func leadIndex(for index: Int) -> Int {
        lyrics.lines[...index].lastIndex { !$0.isBackground } ?? index
    }

    private func interlude(from start: Int, to end: Int, index: Int, lead: Int?, alignment: HorizontalAlignment) -> some View {
        KaraokeInterludeView(
            startMs: start,
            endMs: end,
            currentMs: currentMs >= start && currentMs < end ? currentMs : (currentMs >= end ? end : start),
            isActive: currentMs >= start && currentMs < end && activeLineIndex == lead,
            alignment: alignment
        )
        .id("gap\(index)")
        .padding(.horizontal, horizontalPadding)
    }

    var body: some View {
        let alignment = options.textAlignment.horizontalAlignment
        let duet = options.textAlignment == .duet && lyrics.lines.contains { $0.isOpposite }
        let flip: CGFloat = options.reversedDirection ? -1 : 1

        ScrollViewReader { proxy in
            ScrollView(showsIndicators: false) {
                // Lazy: only the rows near the screen are built, instead of every line of the song.
                LazyVStack(alignment: alignment, spacing: 28) {
                    Spacer().frame(height: 80)

                    if let first = lyrics.lines.first, first.startMs >= KaraokeInterludeView.minimumGapMs {
                        interlude(from: 0, to: first.startMs, index: -1, lead: nil, alignment: alignment)
                    }

                    ForEach(Array(layouts.enumerated()), id: \.offset) { index, layout in
                        KaraokeLineView(
                            layout: layout,
                            // Only the line being sung needs the live position. The others get a constant
                            // (before / after the whole line), so SwiftUI sees unchanged input and does not
                            // redraw them on every frame.
                            currentMs: lineMs(for: index),

                            isActiveLine: index == activeLineIndex || isStillSung(index),
                            availableWidth: max(0, screenWidth - horizontalPadding * 2),
                            alignment: duet
                                ? (lyrics.lines.indices.contains(index) && lyrics.lines[index].isOpposite ? .trailing : .leading)
                                : alignment,
                            isBackground: lyrics.lines.indices.contains(index) && lyrics.lines[index].isBackground
                        )
                        .id(index)
                        .padding(.horizontal, horizontalPadding)
                        .scaleEffect(x: 1, y: flip)

                        if index + 1 < lyrics.lines.count {
                            let lead = leadIndex(for: index)
                            let gapStart = lyrics.lines[lead...index].map(\.endMs).max() ?? lyrics.lines[index].endMs
                            let gapEnd = lyrics.lines[index + 1].startMs
                            if gapEnd - gapStart >= KaraokeInterludeView.minimumGapMs {
                                interlude(from: gapStart, to: gapEnd, index: index, lead: lead, alignment: alignment)
                            }
                        }
                    }

                    KaraokeCreditsFooterView(lyrics: lyrics)
                        .scaleEffect(x: 1, y: flip)

                    Spacer().frame(height: 200)
                }
                .frame(maxWidth: .infinity)
            }
            .onAppear {
                guard let activeLineIndex = activeLineIndex, activeLineIndex < lyrics.lines.count else { return }
                proxy.scrollTo(activeLineIndex, anchor: UnitPoint(x: 0.5, y: 0.38))
            }
            .onChange(of: activeLineIndex) { newIndex in
                // No active line: the song went back to its intro, so show its beginning.
                let target = newIndex ?? 0
                guard target < lyrics.lines.count else { return }
                // Single-curve stand-in for SpicyLyrics' overshoot scroll.
                withAnimation(.timingCurve(0.3, 1.4, 0.7, 1.0, duration: 0.8)) {
                    proxy.scrollTo(target, anchor: UnitPoint(x: 0.5, y: 0.38))
                }
            }
            .onChange(of: screenWidth) { _ in
                // Rotated: the lines wrap differently, so the active one is somewhere else.
                guard let activeLineIndex = activeLineIndex, activeLineIndex < lyrics.lines.count else { return }
                DispatchQueue.main.async {
                    proxy.scrollTo(activeLineIndex, anchor: UnitPoint(x: 0.5, y: 0.38))
                }
            }
            // Flip the list and counter-flip rows; y-only so leading/trailing alignment isn't mirrored.
            .scaleEffect(x: 1, y: flip)
        }
        .environment(\.layoutDirection, lyrics.isRTL ? .rightToLeft : .leftToRight)
    }
}
