import SwiftUI
import UIKit

/// Advances the lyrics position only while something can actually change: playback is running and the app
/// is on screen. Paused and backgrounded views stop their timer; a seek while paused still redraws once.
@available(iOS 15.0, *)
final class KaraokeFrameClock: ObservableObject {
    @Published private(set) var currentMs: Int = 0
    /// True in normal mode: word progress is smoothed between updates like before. Low Power Mode uses the
    /// lighter, direct updates.
    @Published private(set) var smoothsProgress: Bool

    private var timer: Timer?
    private var isPlaying: Bool
    private var isActive: Bool
    private var isLowPower: Bool
    private var highlightWords: Bool
    private var observers: [NSObjectProtocol] = []
    private let tracker = KaraokePlaybackTracker.shared

    init() {
        let process = ProcessInfo.processInfo
        isPlaying = tracker.isPlaying()
        isActive = UIApplication.shared.applicationState == .active
        isLowPower = process.isLowPowerModeEnabled
        smoothsProgress = !isLowPower
        highlightWords = UserDefaults.karaokeOptions.wordSyncHighlight
        currentMs = tracker.currentPositionMs()

        let center = NotificationCenter.default
        observers = [
            center.addObserver(forName: .eeveeKaraokePlaybackChanged, object: nil, queue: .main) { [weak self] _ in
                self?.playbackChanged()
            },
            center.addObserver(forName: .eeveePowerStateChanged, object: nil, queue: .main) { [weak self] _ in
                self?.powerChanged()
            },
            center.addObserver(forName: .eeveeKaraokeLyricsChanged, object: nil, queue: .main) { [weak self] _ in
                // New or upgraded lyrics while paused: redraw the one static frame.
                self?.sample()
            },
            center.addObserver(forName: .eeveeKaraokeOptionsChanged, object: nil, queue: .main) { [weak self] _ in
                self?.optionsChanged()
            },
            center.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
                self?.setActive(false)
            },
            center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
                self?.setActive(true)
            },
        ]
        schedule()
    }

    deinit {
        timer?.invalidate()
        observers.forEach { NotificationCenter.default.removeObserver($0) }
    }

    /// Normal mode keeps the original 30 fps smooth updates. Low Power Mode uses the lighter update rate.
    private var frameInterval: Double {
        guard isLowPower else { return 1.0 / 30.0 }
        return highlightWords ? 1.0 / 30.0 : 1.0 / 12.0
    }

    private func schedule() {
        timer?.invalidate()
        timer = nil
        guard isPlaying, isActive else { return }
        let interval = frameInterval
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            self?.sample()
        }
        // Low Power Mode lets the system shift ticks to save power. Normal mode needs even spacing.
        timer.tolerance = isLowPower ? interval * 0.2 : 0
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func sample() {
        currentMs = tracker.currentPositionMs()
    }

    private func playbackChanged() {
        let playing = tracker.isPlaying()
        if playing != isPlaying {
            isPlaying = playing
            if playing {
                sample()
                schedule()
            } else {
                schedule()
                sample()
            }
        } else if !playing {
            // Seek while paused: no timer is running, so take this one updated position.
            sample()
        }
    }

    private func powerChanged() {
        let low = ProcessInfo.processInfo.isLowPowerModeEnabled
        guard low != isLowPower else { return }
        isLowPower = low
        smoothsProgress = !low
        schedule()
    }

    private func optionsChanged() {
        let highlight = UserDefaults.karaokeOptions.wordSyncHighlight
        guard highlight != highlightWords else { return }
        highlightWords = highlight
        schedule()
    }

    private func setActive(_ active: Bool) {
        guard active != isActive else { return }
        isActive = active
        if active {
            sample()
            schedule()
        } else {
            schedule()
        }
    }
}

@available(iOS 15.0, *)
struct KaraokeFrameTicker<Content: View>: View {
    @StateObject private var clock = KaraokeFrameClock()
    private let content: (Int, Bool) -> Content

    init(@ViewBuilder content: @escaping (Int, Bool) -> Content) {
        self.content = content
    }

    var body: some View {
        content(clock.currentMs, clock.smoothsProgress)
    }
}

@available(iOS 15.0, *)
struct KaraokeLyricsView: View {
    var onDismiss: () -> Void
    @StateObject private var model: KaraokeLyricsViewModel
    private let style: KaraokeRenderStyle
    @State private var copies = 0
    @State private var showsCopied = false

    init(trackId: String?, lyrics: KaraokeLyricsDto, onDismiss: @escaping () -> Void) {
        self.onDismiss = onDismiss
        self.style = KaraokeRenderStyle.current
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
                if let lyrics = model.lyrics, let plan = model.playbackPlan {
                    content(lyrics: lyrics, layouts: model.layouts, plan: plan, screenWidth: geo.size.width)
                        // A new song starts from its own scroll position and state.
                        .id(model.trackId)
                }
                closeButton
                if model.lyrics != nil, UserDefaults.lyricsTimingEnabled {
                    timingOffsetControls
                }
                copiedNotice
            }
        }
        .preferredColorScheme(.dark)
    }

    private func content(
        lyrics: KaraokeLyricsDto,
        layouts: [KaraokeLineLayout],
        plan: KaraokePlaybackPlan,
        screenWidth: CGFloat
    ) -> some View {
        KaraokeFrameTicker { currentMs, smoothsProgress in
            // The user's timing correction shifts the position this view compares line timestamps against,
            // instead of rewriting the stored lyrics: a positive offset therefore shows every line later.
            let adjustedMs = currentMs - model.timingOffsetMs

            KaraokeScrollingLines(
                lyrics: lyrics,
                layouts: layouts,
                plan: plan,
                colors: style.colors,
                blurRadius: style.blurRadius,
                lineVersion: model.layoutVersion,
                currentMs: adjustedMs,
                activeLineIndex: plan.activeLineIndex(at: adjustedMs),
                screenWidth: screenWidth,
                smoothsProgress: smoothsProgress,
                onTap: { index in
                    guard plan.lines.indices.contains(index), model.play(from: plan.lines[index]) else { return false }
                    PlayerHaptics.impact()
                    return true
                },
                onLongPress: { index in
                    guard lyrics.lines.indices.contains(index) else { return }
                    copy(lyrics.lines[index].plainText)
                }
            )
        }
    }

    private func copy(_ text: String) {
        UIPasteboard.general.string = text
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        copies += 1
        let copy = copies
        withAnimation(.easeOut(duration: 0.2)) { showsCopied = true }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
            guard copy == copies else { return }
            withAnimation(.easeIn(duration: 0.3)) { showsCopied = false }
        }
    }

    /// Symbols only, so it needs no translation.
    @ViewBuilder private var copiedNotice: some View {
        if showsCopied {
            HStack(spacing: 8) {
                Image(systemName: "doc.on.doc.fill")
                Image(systemName: "checkmark")
            }
            .font(.system(size: 16, weight: .semibold))
            .foregroundColor(.white)
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            .background(Capsule().fill(Color.black.opacity(0.6)))
            .frame(maxWidth: .infinity)
            .padding(.top, 50)
            .allowsHitTesting(false)
            .transition(.opacity)
        }
    }

    /// Per-track lyrics timing correction: step the current song's lyrics ±0.1 s at a time while watching
    /// them, or clear the song's own value. The label shows the correction in effect (global + this track's).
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
    let plan: KaraokePlaybackPlan
    let colors: KaraokeWordColors
    let blurRadius: CGFloat
    let lineVersion: Int
    let currentMs: Int
    let activeLineIndex: Int?
    let screenWidth: CGFloat
    let smoothsProgress: Bool
    /// True when the song goes to that line.
    let onTap: (Int) -> Bool
    let onLongPress: (Int) -> Void

    /// A class: scrolling must not redraw the view.
    @State private var hold = KaraokeScrollHold()

    private let horizontalPadding: CGFloat = 24

    private func scroll(_ proxy: ScrollViewProxy, to index: Int) {
        // Single-curve stand-in for SpicyLyrics' overshoot scroll.
        withAnimation(.timingCurve(0.3, 1.4, 0.7, 1.0, duration: 0.8)) {
            proxy.scrollTo(index, anchor: UnitPoint(x: 0.5, y: 0.38))
        }
    }

    private func interlude(_ interlude: KaraokePlaybackPlan.Interlude, id: String) -> some View {
        KaraokeInterludeView(
            startMs: interlude.startMs,
            endMs: interlude.endMs,
            currentMs: interlude.currentMs(at: currentMs),
            isActive: interlude.isActive(at: currentMs, activeLineIndex: activeLineIndex),
            alignment: interlude.alignment.horizontalAlignment
        )
        .id(id)
        .padding(.horizontal, horizontalPadding)
    }

    var body: some View {
        let flip: CGFloat = plan.isReversed ? -1 : 1

        ScrollViewReader { proxy in
            ScrollView(showsIndicators: false) {
                // Lazy: only the rows near the screen are built, instead of every line of the song.
                LazyVStack(alignment: plan.stackAlignment.horizontalAlignment, spacing: 28) {
                    Spacer().frame(height: 80)

                    if let intro = plan.introInterlude {
                        interlude(intro, id: "gap-1")
                    }

                    ForEach(layouts.indices, id: \.self) { index in
                        if plan.lines.indices.contains(index) {
                            let layout = layouts[index]
                            let line = plan.lines[index]
                            KaraokeLineView(
                                layout: layout,
                                // Only the line being sung needs the live position.
                                currentMs: plan.lineMs(for: index, at: currentMs, activeLineIndex: activeLineIndex),
                                isActiveLine: index == activeLineIndex || plan.isStillSung(index, at: currentMs),
                                availableWidth: max(0, screenWidth - horizontalPadding * 2),
                                alignment: line.alignment,
                                lineVersion: lineVersion,
                                colors: colors,
                                blurRadius: blurRadius,
                                isBackground: line.isBackground,
                                smoothsProgress: smoothsProgress
                            )
                            .equatable()
                            .id(index)
                            .padding(.horizontal, horizontalPadding)
                            .contentShape(Rectangle())
                            // The tap goes first: a long press on its own would keep the list from scrolling.
                            .onTapGesture {
                                guard onTap(index) else { return }
                                hold.tapped(index, at: CACurrentMediaTime())
                                scroll(proxy, to: index)
                            }
                            .onLongPressGesture { onLongPress(index) }
                            .scaleEffect(x: 1, y: flip)

                            if let gap = line.interludeAfter {
                                interlude(gap, id: "gap\(index)")
                            }
                        }
                    }

                    KaraokeCreditsFooterView(lyrics: lyrics)
                        .scaleEffect(x: 1, y: flip)

                    Spacer().frame(height: 200)
                }
                .frame(maxWidth: .infinity)
            }
            .modifier(KaraokeScrollWatcher(hold: hold))
            .onAppear {
                guard let activeLineIndex = activeLineIndex, activeLineIndex < lyrics.lines.count else { return }
                proxy.scrollTo(activeLineIndex, anchor: UnitPoint(x: 0.5, y: 0.38))
            }
            // While the song plays this is evaluated on every tick, so it also notices the end of the hold.
            .onChange(of: hold.line(following: activeLineIndex, at: CACurrentMediaTime())) { newIndex in
                // No active line: the song went back to its intro, so show its beginning.
                let target = newIndex ?? 0
                guard target < lyrics.lines.count else { return }
                scroll(proxy, to: target)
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
        .environment(\.layoutDirection, plan.isRTL ? .rightToLeft : .leftToRight)
    }
}

/// Tells the hold when the user, and not the view itself, scrolls the lyrics.
@available(iOS 15.0, *)
private struct KaraokeScrollWatcher: ViewModifier {
    let hold: KaraokeScrollHold

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content.onScrollPhaseChange { _, phase in
                hold.scrolling(phase == .interacting || phase == .decelerating, at: CACurrentMediaTime())
            }
        } else {
            content.simultaneousGesture(DragGesture(minimumDistance: 10).onChanged { _ in
                hold.scrolled(at: CACurrentMediaTime())
            })
        }
    }
}
