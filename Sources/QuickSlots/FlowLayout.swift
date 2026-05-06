import SwiftUI

/// A wrapping horizontal flow layout. Items pack left-to-right and wrap to a new row
/// when the next item would overflow the available width.
///
/// The key correctness invariant: `sizeThatFits` and `placeSubviews` must use the same
/// wrap-width, otherwise the parent reserves the wrong amount of vertical space and the
/// next sibling visually overlaps our content.
struct FlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        // Use proposed width when finite; otherwise fall back to the widest single
        // subview's width (single-column layout). This guarantees the height we report
        // matches what placeSubviews will produce.
        let maxWidth: CGFloat
        if let w = proposal.width, w.isFinite, w > 0 {
            maxWidth = w
        } else {
            maxWidth = subviews.map { $0.sizeThatFits(.unspecified).width }.max() ?? 0
        }
        return computeLayout(maxWidth: maxWidth, subviews: subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let result = computeLayout(maxWidth: bounds.width, subviews: subviews)
        for (idx, frame) in result.frames.enumerated() {
            subviews[idx].place(
                at: CGPoint(x: bounds.minX + frame.origin.x, y: bounds.minY + frame.origin.y),
                proposal: ProposedViewSize(width: frame.width, height: frame.height)
            )
        }
    }

    private func computeLayout(maxWidth: CGFloat, subviews: Subviews) -> (size: CGSize, frames: [CGRect]) {
        var frames: [CGRect] = []
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var maxRowWidth: CGFloat = 0

        for sub in subviews {
            let size = sub.sizeThatFits(.unspecified)
            if x + size.width > maxWidth, x > 0 {
                maxRowWidth = max(maxRowWidth, x - spacing)
                y += rowHeight + spacing
                x = 0
                rowHeight = 0
            }
            frames.append(CGRect(x: x, y: y, width: size.width, height: size.height))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
        if x > 0 {
            maxRowWidth = max(maxRowWidth, x - spacing)
        }
        return (CGSize(width: max(0, maxRowWidth), height: y + rowHeight), frames)
    }
}
