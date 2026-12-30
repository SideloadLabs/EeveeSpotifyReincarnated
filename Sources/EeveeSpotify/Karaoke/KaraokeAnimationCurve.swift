import Foundation

/// A keyframe-based curve, matching the real SpicyLyrics extension's AnimationPoint arrays
/// (LyricsAnimator.ts) — e.g. scale goes from 0.95 at progress=0, up to 1.0505 at progress=0.7.
struct KaraokeAnimationCurve {
    let points: [(time: Double, value: Double)]

    /// progress should be 0...1. Values outside that range clamp to the
    /// first/last keyframe.
    func value(at progress: Double) -> Double {
        let p = min(1, max(0, progress))
        guard points.count > 1 else { return points.first?.value ?? 0 }

        for i in 0..<(points.count - 1) {
            let a = points[i]
            let b = points[i + 1]
            if p >= a.time && p <= b.time {
                guard b.time > a.time else { return a.value }
                let localT = (p - a.time) / (b.time - a.time)
                return a.value + (b.value - a.value) * localT
            }
        }
        return points.last?.value ?? 0
    }

    // Matches ScaleRange in LyricsAnimator.ts — word-level scale pop.
    static let wordScale = KaraokeAnimationCurve(points: [
        (0, 0.95), (0.7, 1.0505), (1, 1.0),
    ])

    // Matches GlowRange — ramps to full glow quickly, holds, fades by end.
    static let glow = KaraokeAnimationCurve(points: [
        (0, 0), (0.15, 1), (0.6, 1), (1, 0),
    ])

    // Matches YOffsetRange — a tiny upward bob during the syllable.
    static let yOffset = KaraokeAnimationCurve(points: [
        (0, 1.0 / 100), (0.9, -(1.0 / 60)), (1, 0),
    ])
}
