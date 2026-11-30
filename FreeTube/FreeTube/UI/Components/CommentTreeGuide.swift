import SwiftUI

/// Draws the vertical reply-thread rails for one reply row, including the rounded elbow that
/// connects the parent's rail into this row's avatar.
///
/// YouTube's thread uses straight 1 pt spines and a quarter-circle elbow into each child avatar;
/// there is no square "L" and no last-sibling corner. The elbow only replaces the corner: the
/// parent rail still runs full height whenever a later sibling (or that sibling's subtree) needs
/// to reach it, so the spine stays continuous. Every reply row paints its own guide as a
/// background sized to the row, which makes consecutive rows' rails meet with no seams.
@available(iOS 17.0, *)
struct CommentTreeGuide: View {
    /// Line weight and colour shared with `CommentRootSpine` so the spine above the replies
    /// matches the rails inside them.
    static let lineWidth: CGFloat = 1
    static let lineColor = Color.secondary.opacity(0.35)

    /// Visual depth of the row being drawn (1 = a direct reply).
    let depth: Int
    /// Continuation flags for the ancestor rails, columns `0 ..< depth - 1`. A `false` column is
    /// a completed subtree above this row, so its rail must not run through the row.
    let ancestorContinues: [Bool]
    /// Whether the parent rail runs past this row to a later sibling.
    let parentBarContinues: Bool
    /// Horizontal distance between adjacent rails.
    let step: CGFloat
    /// Centre of the first rail, measured from the guide's leading edge.
    let firstRailX: CGFloat
    /// Distance from the guide's leading edge to this row's avatar, i.e. the row's indent.
    let indentWidth: CGFloat
    /// Vertical centre of this row's avatar, from the top of the row. `0` suppresses the elbow
    /// for rows that have no avatar (such as a branch's Read more control).
    let avatarCenterY: CGFloat
    /// Radius of the elbow. The reference curve is roughly as wide as the gap it spans.
    var cornerRadius: CGFloat = 12
    /// Gap left between the end of the elbow and the avatar's edge.
    var armGap: CGFloat = 4

    var body: some View {
        Canvas { context, size in
            let straight = StrokeStyle(lineWidth: Self.lineWidth, lineCap: .butt)
            let curved = StrokeStyle(lineWidth: Self.lineWidth, lineCap: .round)

            // Ancestor rails: this row lives inside each open subtree, so they pass straight
            // through the full row height.
            for (column, continues) in ancestorContinues.enumerated() where continues {
                let x = firstRailX + CGFloat(column) * step
                var rail = Path()
                rail.move(to: CGPoint(x: x, y: 0))
                rail.addLine(to: CGPoint(x: x, y: size.height))
                context.stroke(rail, with: .color(Self.lineColor), style: straight)
            }

            let parentX = firstRailX + CGFloat(max(depth, 1) - 1) * step

            if parentBarContinues {
                var rail = Path()
                rail.move(to: CGPoint(x: parentX, y: 0))
                rail.addLine(to: CGPoint(x: parentX, y: size.height))
                context.stroke(rail, with: .color(Self.lineColor), style: straight)
            }

            // Parent rail: drop from above, sweep right, and stop just short of the avatar.
            guard depth >= 1, avatarCenterY > 0, avatarCenterY < size.height else { return }
            let armEndX = indentWidth - armGap
            let travel = armEndX - parentX
            guard travel > 0.5 else { return }

            let radius = min(cornerRadius, avatarCenterY, travel)
            // Cubic control offset that turns the joint into a circular quarter arc.
            let control = radius * 0.552_284_75
            var elbow = Path()
            elbow.move(to: CGPoint(x: parentX, y: 0))
            elbow.addLine(to: CGPoint(x: parentX, y: avatarCenterY - radius))
            elbow.addCurve(
                to: CGPoint(x: parentX + radius, y: avatarCenterY),
                control1: CGPoint(x: parentX, y: avatarCenterY - radius + control),
                control2: CGPoint(x: parentX + radius - control, y: avatarCenterY)
            )
            elbow.addLine(to: CGPoint(x: armEndX, y: avatarCenterY))
            context.stroke(elbow, with: .color(Self.lineColor), style: curved)
        }
        .frame(width: indentWidth)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
