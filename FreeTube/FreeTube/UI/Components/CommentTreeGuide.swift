import SwiftUI

/// Draws the reply-thread rails for one reply row: the ancestor columns that pass through it and
/// the parent rail that curves into this row's avatar.
///
/// YouTube's thread is a 1 pt spine under each avatar with a quarter-circle elbow into every
/// child. The geometry is measured from the row itself (`GeometryReader`) and handed to a stroked
/// path, because a guide that relies on an unspecified height — a bare `Canvas` in a `.background`
/// inside a lazy stack — is laid out at zero height and paints nothing at all.
///
/// Rails are drawn even when comment avatars are hidden: the row's indent still reserves the
/// avatar column, so the spine keeps showing the thread's structure.
@available(iOS 17.0, *)
struct CommentTreeGuide: View {
    /// Line weight and colour shared with `CommentThreadSpine` so the spine above the replies
    /// matches the rails inside them.
    ///
    /// Use a concrete (non-semantic) colour: `Color.secondary` can resolve to clear when stroked.
    static let lineWidth: CGFloat = 1
    static let lineColor = Color.primary.opacity(0.35)

    /// Visual depth of the row (1 = a direct reply).
    let depth: Int
    /// Continuation flags for the ancestor rails, columns `0 ..< depth - 1`. A `false` column is
    /// a completed subtree above this row, so its rail must not run through the row.
    let ancestorContinues: [Bool]
    /// Whether the parent rail runs past this row to a later sibling (or a clamped child).
    let parentBarContinues: Bool
    /// Horizontal distance between adjacent rails.
    let step: CGFloat
    /// Centre of the first rail, measured from the guide's leading edge.
    let firstRailX: CGFloat
    /// Distance from the guide's leading edge to this row's avatar, i.e. its indent.
    let indentWidth: CGFloat
    /// Vertical centre of this row's avatar, from the top of the row. `0` suppresses the elbow
    /// for rows that have no avatar.
    let avatarCenterY: CGFloat
    /// Radius of the elbow. The reference curve is roughly as wide as the gap it spans.
    var cornerRadius: CGFloat = 12
    /// Gap left between the end of the elbow and the avatar's edge.
    var armGap: CGFloat = 4

    var body: some View {
        GeometryReader { proxy in
            // The overlay hands this view the row's concrete size, so the shape always receives a
            // height. Guarding it here keeps a zero-sized probe from drawing a diagonal stub.
            let height = proxy.size.height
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
            .stroke(
                Self.lineColor,
                // Butt caps: consecutive rows' rails share an exact edge, so no cap bleeds into
                // the neighbouring row and doubles the alpha at every row boundary.
                style: StrokeStyle(lineWidth: Self.lineWidth, lineCap: .butt, lineJoin: .round)
            )
            .frame(width: max(indentWidth, 1), height: max(height, 1), alignment: .topLeading)
        }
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

        // Ancestor rails: this row lives inside each open subtree, so they pass straight through
        // the full row height and meet the rails of the rows above and below with no seam.
        for (column, continues) in ancestorContinues.enumerated() where continues {
            let x = firstRailX + CGFloat(column) * step
            path.move(to: CGPoint(x: x, y: 0))
            path.addLine(to: CGPoint(x: x, y: height))
        }

        let parentX = firstRailX + CGFloat(max(depth, 1) - 1) * step

        // Parent rail: drop from above, sweep right, and stop just short of the avatar. The rail
        // and the elbow are one subpath, because the curve's initial tangent is vertical: the
        // joint is collinear, so it strokes as a single 1 pt line. Starting the elbow as a second
        // subpath on top of a full-height rail gives the joint a cap and an antialiasing seam,
        // which is what made the branch look wider and slightly offset from the line above it.
        let armEndX = indentWidth - armGap
        let travel = armEndX - parentX
        let hasElbow = depth >= 1
            && avatarCenterY > 0
            && avatarCenterY < height
            && travel > 0.5

        if hasElbow {
            let radius = min(cornerRadius, avatarCenterY, travel)
            // Cubic control offset that turns the joint into a circular quarter arc.
            let control = radius * 0.552_284_75
            let curveStartY = avatarCenterY - radius

            path.move(to: CGPoint(x: parentX, y: 0))
            path.addLine(to: CGPoint(x: parentX, y: curveStartY))
            path.addCurve(
                to: CGPoint(x: parentX + radius, y: avatarCenterY),
                control1: CGPoint(x: parentX, y: curveStartY + control),
                control2: CGPoint(x: parentX + radius - control, y: avatarCenterY)
            )
            path.addLine(to: CGPoint(x: armEndX, y: avatarCenterY))

            if parentBarContinues {
                // Continue past the branch to a later sibling. This subpath starts exactly on the
                // elbow's start point, so its butt cap lies on the rail instead of beside it.
                path.move(to: CGPoint(x: parentX, y: curveStartY))
                path.addLine(to: CGPoint(x: parentX, y: height))
            }
        } else if parentBarContinues {
            path.move(to: CGPoint(x: parentX, y: 0))
            path.addLine(to: CGPoint(x: parentX, y: height))
        }

        return path
    }
}
