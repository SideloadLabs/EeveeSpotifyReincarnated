import SwiftUI

/// Wraps child views onto multiple rows when they don't fit the available
/// width — needed so karaoke lines wrap naturally at the screen edge like
/// real running text, rather than being clipped or forced onto one line —
/// and positions each wrapped row per `alignment` (centered by default,
/// matching Spotify's own lyrics view and Spicetify's, rather than ragged
/// left-aligned text; configurable via the left/center/right setting).
///
/// SwiftUI's Layout protocol (the clean way to do this) is iOS 16+. This
/// project's only existing @available check gates at iOS 15, so on iOS 15
/// devices we fall back to a simple non-wrapping, centered HStack instead
/// of crashing — lines will run off-screen on iOS 15 rather than wrapping,
/// which is a known limitation rather than a silent bug, until/unless iOS
/// 15 support for this specific view is worth a more involved
/// manual-wrapping fallback.
struct KaraokeFlowLayout<Content: View>: View {
    let spacing: CGFloat
    var alignment: HorizontalAlignment = .center
    @ViewBuilder let content: () -> Content

    var body: some View {
        if #available(iOS 16.0, *) {
            KaraokeFlowLayoutImpl(spacing: spacing, alignment: alignment) {
                content()
            }
        } else {
            HStack(spacing: spacing) {
                content()
            }
            .frame(maxWidth: .infinity, alignment: Alignment(horizontal: alignment, vertical: .center))
        }
    }
}

@available(iOS 16.0, *)
private struct KaraokeJoinedKey: LayoutValueKey {
    static let defaultValue = false
}

extension View {
    /// Marks a karaoke piece as glued to the previous one (no gap between them).
    @ViewBuilder func karaokeJoinedToPrevious(_ joined: Bool) -> some View {
        if #available(iOS 16.0, *) {
            self.layoutValue(key: KaraokeJoinedKey.self, value: joined)
        } else {
            self
        }
    }
}

@available(iOS 16.0, *)
private struct KaraokeFlowLayoutImpl: Layout {
    let spacing: CGFloat
    var alignment: HorizontalAlignment = .center

    /// One wrapped row: which subview indices it contains, their
    /// individually-measured sizes, and the row's total content width
    /// (sum of subview widths + interior spacing). Computing this width
    /// up front — rather than just placing subviews left-to-right as
    /// they're measured — is what lets placeSubviews center each row
    /// within the available width instead of starting it flush at the
    /// leading edge.
    private struct Row {
        var indices: [Int] = []
        var sizes: [CGSize] = []
        var proposals: [ProposedViewSize] = []
        /// Gap before each piece (0 for the first piece of a row and for glued CJK pieces).
        var gaps: [CGFloat] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    /// A piece wider than the whole row (a long word, or text of a script without spaces)
    /// wraps inside itself instead of running off the screen.
    private func measure(_ subview: LayoutSubview, maxWidth: CGFloat) -> (size: CGSize, proposal: ProposedViewSize) {
        let natural = subview.sizeThatFits(.unspecified)
        guard maxWidth > 0, natural.width > maxWidth else { return (natural, .unspecified) }
        let limited = ProposedViewSize(width: maxWidth, height: nil)
        return (subview.sizeThatFits(limited), limited)
    }

    private func computeRows(subviews: Subviews, maxWidth: CGFloat) -> [Row] {
        var rows: [Row] = []
        var current = Row()

        for (index, subview) in subviews.enumerated() {
            let (size, proposal) = measure(subview, maxWidth: maxWidth)
            let gap: CGFloat = (current.indices.isEmpty || subview[KaraokeJoinedKey.self]) ? 0 : spacing
            if !current.indices.isEmpty && current.width + gap + size.width > maxWidth {
                rows.append(current)
                current = Row()
            }
            let lead: CGFloat = current.indices.isEmpty ? 0 : (subview[KaraokeJoinedKey.self] ? 0 : spacing)
            current.indices.append(index)
            current.sizes.append(size)
            current.proposals.append(proposal)
            current.gaps.append(lead)
            current.width += lead + size.width
            current.height = max(current.height, size.height)
        }
        if !current.indices.isEmpty {
            rows.append(current)
        }
        return rows
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        let rows = computeRows(subviews: subviews, maxWidth: maxWidth)
        let totalHeight = rows.reduce(CGFloat(0)) { $0 + $1.height }
            + CGFloat(max(0, rows.count - 1)) * spacing
        return CGSize(width: maxWidth, height: totalHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let rows = computeRows(subviews: subviews, maxWidth: bounds.width)
        var y = bounds.minY

        for row in rows {
            // Position this row's total content width within the available
            // width per `alignment` — centering (the default) is what makes
            // lyrics read centered like Spotify's own lyrics view instead of
            // ragged left-aligned text; leading/trailing support the
            // left/right alignment setting.
            var x: CGFloat
            switch alignment {
            case .leading:
                x = bounds.minX
            case .trailing:
                x = bounds.maxX - row.width
            default:
                x = bounds.minX + (bounds.width - row.width) / 2
            }

            for (offset, index) in row.indices.enumerated() {
                let size = row.sizes[offset]
                x += row.gaps[offset]
                subviews[index].place(at: CGPoint(x: x, y: y), proposal: row.proposals[offset])
                x += size.width
            }
            y += row.height + spacing
        }
    }
}
