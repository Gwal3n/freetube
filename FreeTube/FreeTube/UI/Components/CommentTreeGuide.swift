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
    ///
    /// Use a concrete (non-semantic) colour: `Color.secondary` often resolves to clear inside
    /// canvas/shape strokes and the rails disappear.
    static let lineWidth: CGFloat = 1
    static let lineColor = Color.primary.opacity(0.28)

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
    /// Distance from the guide's leading edge to this row's avatar, i.e. its indent.
    let indentWidth: CGFloat
    /// Vertical centre of this row's avatar, from the top of the row. `0` suppresses the elbow
    /// for rows that have no avatar (such as a branch's Read more control).
    let avatarCenterY: CGFloat
    /// Radius of the elbow. The reference curve is roughly as wide as the gap it spans.
    var cornerRadius: CGFloat = 12
    /// Gap left between the end of the elbow and the avatar's edge.
    var armGap: CGFloat = 4

    var body: some View {
        // A Shape (unlike a bare Canvas) reliably fills the height proposed by `.background`.
        CommentTreeGuideShape(
            depth: depth,
            ancestorContinues: ancestorContinues,
            parentBarContinues: parentBarContinues,
            step: step,
            firstRailX: firstRailX,
            indentWidth: indentWidth,
            avatarCenterY: avatarCenterY,
            cornerRadius: cornerRadius,
            armGap: armGap
        )
        .stroke(Self.lineColor, style: StrokeStyle(lineWidth: Self.lineWidth, lineCap: .round, lineJoin: .round))
        .frame(width: max(indentWidth, 1))
        .frame(maxHeight: .infinity)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

@available(iOS 17.0, *)
private struct CommentTreeGuideShape: Shape {
    let depth: Int
    let ancestorContinues: [Bool]
    let parentBarContinues: Bool
    let step: CGFloat
    let firstRailX: CGFloat
    let indentWidth: CGFloat
    let avatarCenterY: CGFloat
    var cornerRadius: CGFloat
    var armGap: CGFloat

    func path(in rect: CGRect) -> Path {
        var path = Path()
        let height = rect.height
        guard height > 0.5 else { return path }

        for (column, continues) in ancestorContinues.enumerated() where continues {
            let x = firstRailX + CGFloat(column) * step
            path.move(to: CGPoint(x: x, y: 0))
            path.addLine(to: CGPoint(x: x, y: height))
        }

        let parentX = firstRailX + CGFloat(max(depth, 1) - 1) * step

        if parentBarContinues {
            path.move(to: CGPoint(x: parentX, y: 0))
            path.addLine(to: CGPoint(x: parentX, y: height))
        }

        // Parent rail: drop from above, sweep right, and stop just short of the avatar.
        guard depth >= 1, avatarCenterY > 0, avatarCenterY < height else { return path }
        let armEndX = indentWidth - armGap
        let travel = armEndX - parentX
        guard travel > 0.5 else { return path }

        let radius = min(cornerRadius, avatarCenterY, travel)
        let control = radius * 0.552_284_75
        path.move(to: CGPoint(x: parentX, y: 0))
        path.addLine(to: CGPoint(x: parentX, y: avatarCenterY - radius))
        path.addCurve(
            to: CGPoint(x: parentX + radius, y: avatarCenterY),
            control1: CGPoint(x: parentX, y: avatarCenterY - radius + control),
            control2: CGPoint(x: parentX + radius - control, y: avatarCenterY)
        )
        path.addLine(to: CGPoint(x: armEndX, y: avatarCenterY))
        return path
    }
}
