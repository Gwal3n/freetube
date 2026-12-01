import SwiftUI

/// Draws the reply-thread rails for one reply row: the ancestor columns that pass through it, the
/// parent rail that curves into this row, and the spine that carries the thread down into this
/// row's own replies.
///
/// YouTube's thread is a 1 pt spine under each avatar with a quarter-circle elbow into every
/// child. The geometry is measured from the row itself (`GeometryReader`) and handed to a stroked
/// path, because a guide that relies on an unspecified height — a bare `Canvas` in a `.background`
/// inside a lazy stack — is laid out at zero height and paints nothing at all.
///
/// Rails are drawn even when comment avatars are hidden. The tree keeps the avatar column as an
/// empty gutter in that case, so the spine still runs clear of the text and the elbow ends just
/// before the comment instead of on top of it.
@available(iOS 17.0, *)
struct CommentTreeGuide: View {
    /// Line weight and colour shared with `CommentThreadSpine` so the spine above the replies
    /// matches the rails inside them.
    ///
    /// Use a concrete (non-semantic) colour: `Color.secondary` can resolve to clear when stroked.
    static let lineWidth: CGFloat = 1
    static let lineColor = Color.primary.opacity(0.35)
    /// Gap left between the end of an elbow and the avatar or text it points at.
    static let armGap: CGFloat = 4
    /// Gutter between a rail column and the row's text when commenter photos are hidden. The
    /// rail shares the row with the text, so it needs its own clear column.
    static let hiddenRailGap: CGFloat = 10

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
    /// Vertical centre of this row's avatar (or of its author line when avatars are hidden), from
    /// the top of the row. `0` suppresses the elbow for rows that have no avatar.
    let avatarCenterY: CGFloat
    /// X where the elbow's horizontal arm ends, measured from the guide's leading edge. With
    /// avatars shown this is just before the avatar; with avatars hidden it is just before the
    /// text, because there is no avatar to aim at.
    let armEndX: CGFloat
    /// Column of the spine that continues into this row's replies, or `nil` when the row has no
    /// children or is visually clamped.
    let childrenSpineX: CGFloat?
    /// Y where that spine starts. With avatars hidden it starts on the elbow's arm, so the branch
    /// reads as one continuous stroke rather than a curve with a floating stub below it.
    let childrenSpineStartY: CGFloat
    /// Radius of the elbow. The reference curve is roughly as wide as the gap it spans.
    var cornerRadius: CGFloat = 12

    var body: some View {
        GeometryReader { proxy in
            // The overlay hands this view the row's concrete size, so the shape always receives a
            // height. Guarding it here keeps a zero-sized probe from drawing a diagonal stub.
            CommentTreeGuideShape(
                depth: depth,
                ancestorContinues: ancestorContinues,
                parentBarContinues: parentBarContinues,
                step: step,
                firstRailX: firstRailX,
                avatarCenterY: avatarCenterY,
                armEndX: armEndX,
                childrenSpineX: childrenSpineX,
                childrenSpineStartY: childrenSpineStartY,
                cornerRadius: cornerRadius
            )
            .stroke(
                Self.lineColor,
                // Butt caps: consecutive rows' rails share an exact edge, so no cap bleeds into
                // the neighbouring row and doubles the alpha at every row boundary.
                style: StrokeStyle(lineWidth: Self.lineWidth, lineCap: .butt, lineJoin: .round)
            )
            // Full row width, not just the indent: the children spine and the hidden-avatar arm
            // both reach past the indent column.
            .frame(width: proxy.size.width, height: max(proxy.size.height, 1), alignment: .topLeading)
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
    let avatarCenterY: CGFloat
    let armEndX: CGFloat
    let childrenSpineX: CGFloat?
    let childrenSpineStartY: CGFloat
    var cornerRadius: CGFloat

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

        if parentBarContinues {
            path.move(to: CGPoint(x: parentX, y: 0))
            path.addLine(to: CGPoint(x: parentX, y: height))
        }

        // Subtree spine. Drawn in the same path as the elbow so the shared pixels are stroked once:
        // a separate overlay would composite twice at the branch point and brighten it. This runs
        // even for a row too short to hold its elbow, so a reply block never loses its rail.
        if let childrenSpineX {
            path.move(to: CGPoint(x: childrenSpineX, y: min(childrenSpineStartY, height)))
            path.addLine(to: CGPoint(x: childrenSpineX, y: height))
        }

        // Parent rail: sweep right towards the avatar (or the text when avatars are hidden). When
        // the rail already runs past this row the elbow starts on the rail instead of redrawing
        // its top segment — stroking the same pixels twice doubles the alpha and makes the
        // junction glow brighter than the line.
        guard depth >= 1, avatarCenterY > 0, avatarCenterY < height else { return path }
        let travel = armEndX - parentX
        guard travel > 0.5 else { return path }

        let radius = min(cornerRadius, avatarCenterY, travel)
        // Cubic control offset that turns the joint into a circular quarter arc.
        let control = radius * 0.552_284_75
        let curveStartY = avatarCenterY - radius

        if parentBarContinues {
            path.move(to: CGPoint(x: parentX, y: curveStartY))
        } else {
            path.move(to: CGPoint(x: parentX, y: 0))
            path.addLine(to: CGPoint(x: parentX, y: curveStartY))
        }
        path.addCurve(
            to: CGPoint(x: parentX + radius, y: avatarCenterY),
            control1: CGPoint(x: parentX, y: curveStartY + control),
            control2: CGPoint(x: parentX + radius - control, y: avatarCenterY)
        )
        path.addLine(to: CGPoint(x: armEndX, y: avatarCenterY))
        return path
    }
}
