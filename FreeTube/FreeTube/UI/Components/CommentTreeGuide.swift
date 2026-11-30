import SwiftUI

/// Vertical spine tree guide for nested comment replies, matching YouTube's reply thread.
///
/// YouTube draws a straight vertical rail under each ancestor's avatar and indents the next
/// level past it. There is no horizontal elbow and no "last sibling" corner: a parent's rail
/// runs through its whole visible subtree, so the rails form continuous vertical lines.
@available(iOS 17.0, *)
struct CommentTreeGuide: View {
    /// Visual depth (1 = a direct reply). Columns `0 ..< depth - 1` are ancestor rails drawn
    /// full height; column `depth - 1` is this row's parent rail.
    let depth: Int
    /// Whether the parent rail continues past this row (later siblings or descendants follow).
    /// When false it stops at the avatar, which is where the parent's subtree ends.
    let parentBarContinues: Bool
    /// Horizontal span of one indent column. Equal to the reply avatar diameter so each rail
    /// lands under its parent avatar's centre and the child avatar sits just to its right.
    var guideWidth: CGFloat = 24
    /// Distance from the top of the row to the avatar's vertical centre.
    var avatarCenterY: CGFloat = 16
    var lineWidth: CGFloat = 1
    var color: Color = Color.secondary.opacity(0.35)

    private var clampedDepth: Int { max(depth, 1) }
    private var ancestorCount: Int { clampedDepth - 1 }

    var body: some View {
        Canvas { context, size in
            let stroke = StrokeStyle(lineWidth: lineWidth, lineCap: .butt)
            let midX = { (column: Int) -> CGFloat in
                CGFloat(column) * guideWidth + guideWidth * 0.5
            }

            // Ancestor rails run the full row height: this row lives inside each of their subtrees.
            for column in 0..<ancestorCount {
                var rail = Path()
                rail.move(to: CGPoint(x: midX(column), y: 0))
                rail.addLine(to: CGPoint(x: midX(column), y: size.height))
                context.stroke(rail, with: .color(color), style: stroke)
            }

            // This row's parent rail: drop from above and stop at the avatar, or continue through
            // the whole row when the parent's subtree keeps going below this row.
            let x = midX(ancestorCount)
            let end = parentBarContinues ? size.height : min(max(avatarCenterY, 0), size.height)
            var stem = Path()
            stem.move(to: CGPoint(x: x, y: 0))
            stem.addLine(to: CGPoint(x: x, y: end))
            context.stroke(stem, with: .color(color), style: stroke)
        }
        .frame(width: guideWidth * CGFloat(clampedDepth))
        .accessibilityHidden(true)
    }
}
