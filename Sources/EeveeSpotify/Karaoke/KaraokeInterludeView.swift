import SwiftUI

/// Spicy Lyrics' instrumental-gap indicator: three dots that fill one
/// after the other across the gap between two lines, then fade out
/// just before the next line.
@available(iOS 15.0, *)
struct KaraokeInterludeView: View {
    let startMs: Int
    let endMs: Int
    let currentMs: Int
    let isActive: Bool
    let alignment: HorizontalAlignment

    /// Gaps shorter than this are not worth an indicator (an assumed
    /// threshold, not copied from Spicy Lyrics).
    static let minimumGapMs = 4_000

    private func fill(forDot index: Int) -> Double {
        let span = Double(max(1, endMs - startMs))
        let third = span / 3
        let raw = (Double(currentMs - startMs) - third * Double(index)) / third
        return min(1, max(0, raw))
    }

    var body: some View {
        HStack(spacing: 10) {
            ForEach(0..<3, id: \.self) { index in
                let amount = isActive ? fill(forDot: index) : (currentMs >= endMs ? 1 : 0)
                Circle()
                    .fill(Color.white.opacity(0.28 + 0.72 * amount))
                    .frame(width: 12, height: 12)
                    .scaleEffect(0.8 + 0.25 * amount)
            }
        }
        .frame(maxWidth: .infinity, alignment: Alignment(horizontal: alignment, vertical: .center))
        .padding(.vertical, 6)
        .opacity(isActive ? 1 : 0)
        .animation(.easeOut(duration: 0.35), value: isActive)
    }
}
