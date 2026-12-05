import SwiftUI
import UIKit

/// How a row's parent elbow meets the row.
enum CommentTreeElbow {
    case none
    /// At a height measured from the top of the row.
    case at(CGFloat)
    /// At the vertical centre of the row.
    case rowCentre
}

/// Where a row's trunk, the rail down to its own children, starts.
enum CommentTreeTrunkStart {
    /// At a height measured from the top of the row.
    case y(CGFloat)
    /// A distance above the bottom edge of the row. Used without avatars, where the trunk hangs from
    /// the thumbs-up row.
    case contentBottom(inset: CGFloat)
}

/// The rail from a comment down to its replies, drawn in that comment's own column.
struct CommentTreeTrunk {
    let column: Int
    let start: CommentTreeTrunkStart
    let highlighted: Bool

    func startY(in height: CGFloat) -> CGFloat {
        switch start {
        case .y(let y):
            return max(0, y)
        case .contentBottom(let inset):
            return max(0, height - inset)
        }
    }
}

/// Everything one row needs to draw its rails. Plain values only, so the drawing never reads the comment.
struct CommentTreeRailSpec {
    /// Where the rails sit for the current avatar setting.
    var geometry: CommentTreeGeometry
    /// Distance from the row's leading edge to its text. The elbow stops just short of it.
    var indentWidth: CGFloat = 0
    var ancestorContinues: [Bool] = []
    /// Column of the parent rail, or nil for a top-level comment, which has no parent.
    var parentColumn: Int? = nil
    var parentBarContinues = false
    var elbow: CommentTreeElbow = .none
    var highlightedColumn: Int? = nil
    var trunk: CommentTreeTrunk? = nil
}

/// Draws one row's rails from its `CommentTreeRailSpec`: the ancestor columns that run past it, its
/// parent rail with the elbow into its text, and the trunk down to its own children.
///
/// The straight pieces are filled rectangles exactly one line wide, aligned to the screen's pixels, so a
/// 1 pt rail covers whole pixels. Stroked, a rail that lands between pixels is antialiased, and where
/// two pieces meet the second stroke darkens the first one's half-covered edges — which is the slightly
/// thicker, bent-looking join. Filled to the pixel grid, the pieces cover identical pixels and the join
/// disappears. Only the elbow is stroked, because it is a curve, and it starts exactly on the crisp end
/// of the straight rail above it.
///
/// The rails are measured from the row itself (`GeometryReader`), so they always have a height to draw
/// into, even inside a lazy stack.
@available(iOS 17.0, *)
struct CommentTreeRails: View {
    static let lineWidth: CGFloat = 1
    /// Opaque, never translucent. Overlapping translucent strokes stack their alpha and the join reads
    /// as a heavier line, while opaque strokes draw to the same colour wherever they sit.
    static let lineColor = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(white: 0.35, alpha: 1)
            : UIColor(white: 0.65, alpha: 1)
    })
    static let highlightedLineColor = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(white: 0.85, alpha: 1)
            : UIColor(white: 0.15, alpha: 1)
    })
    /// Radius of the elbow, and the gap left between its end and the text.
    private static let cornerRadius: CGFloat = 12
    private static let armGap: CGFloat = 4

    let spec: CommentTreeRailSpec
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        GeometryReader { proxy in
            let painting = CommentTreeRailPainting(
                spec: spec,
                height: proxy.size.height,
                scale: max(displayScale, 1),
                lineWidth: Self.lineWidth,
                cornerRadius: Self.cornerRadius,
                armGap: Self.armGap
            )
            ZStack(alignment: .topLeading) {
                ForEach(painting.verticals) { vertical in
                    rectangle(vertical, color: Self.lineColor)
                }
                if let elbow = painting.elbow {
                    CommentTreeElbowShape(elbow: elbow)
                        .stroke(Self.lineColor, style: Self.strokeStyle)
                }
                ForEach(painting.highlightedVerticals) { vertical in
                    rectangle(vertical, color: Self.highlightedLineColor)
                }
                if let elbow = painting.highlightedElbow {
                    CommentTreeElbowShape(elbow: elbow)
                        .stroke(Self.highlightedLineColor, style: Self.strokeStyle)
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func rectangle(_ vertical: CommentTreeVertical, color: Color) -> some View {
        Rectangle()
            .fill(color)
            .frame(width: Self.lineWidth, height: vertical.length)
            .offset(x: vertical.x, y: vertical.top)
    }

    /// Butt caps: the pieces already meet on whole pixels, so caps stay flat rather than adding ends.
    private static var strokeStyle: StrokeStyle {
        StrokeStyle(lineWidth: lineWidth, lineCap: .butt, lineJoin: .round)
    }
}

/// One straight piece of rail, already placed on the pixel grid.
private struct CommentTreeVertical: Identifiable {
    let id: String
    /// Left edge of the piece, snapped to a pixel boundary.
    let x: CGFloat
    let top: CGFloat
    let length: CGFloat
}

/// The curved part of an elbow. Its vertical end sits on the same pixel column as the straight rail
/// above it, and its horizontal arm is centred on a whole pixel row.
private struct CommentTreeElbowPath {
    /// Centre of the rail the elbow comes from.
    let parentX: CGFloat
    /// Where the curve begins, on the crisp end of the straight rail above it.
    let curveStartY: CGFloat
    /// Centre of the horizontal arm, which continues to the elbow's end.
    let elbowY: CGFloat
    /// Where the arm stops, just short of the row's text.
    let armEndX: CGFloat
    let radius: CGFloat
}

/// Everything one row paints, worked out once from its spec.
private struct CommentTreeRailPainting {
    let verticals: [CommentTreeVertical]
    let highlightedVerticals: [CommentTreeVertical]
    let elbow: CommentTreeElbowPath?
    let highlightedElbow: CommentTreeElbowPath?

    init(
        spec: CommentTreeRailSpec,
        height: CGFloat,
        scale: CGFloat,
        lineWidth: CGFloat,
        cornerRadius: CGFloat,
        armGap: CGFloat
    ) {
        var verticals: [CommentTreeVertical] = []
        var highlightedVerticals: [CommentTreeVertical] = []
        var elbow: CommentTreeElbowPath?
        var highlightedElbow: CommentTreeElbowPath?

        if height > 0.5 {
            /// Snaps a length or an edge to the pixel grid.
            func snap(_ value: CGFloat) -> CGFloat {
                (value * scale).rounded() / scale
            }
            /// Centre of a rail, chosen so both edges of its `lineWidth` stroke fall on pixel
            /// boundaries.
            func railCentre(_ value: CGFloat) -> CGFloat {
                snap(value - lineWidth / 2) + lineWidth / 2
            }
            /// Left edge of a rail with the given centre.
            func railEdge(_ centre: CGFloat) -> CGFloat {
                snap(centre - lineWidth / 2)
            }

            let geometry = spec.geometry
            // Both ends run a line width past the row, so neighbouring rows' pieces overlap inside
            // whole pixels instead of meeting on the boundary.
            let top = -lineWidth
            let bottom = height + lineWidth
            let highlightedColumn = spec.highlightedColumn

            func append(_ column: Int, from start: CGFloat, to end: CGFloat) {
                guard end > start else { return }
                let vertical = CommentTreeVertical(
                    id: "\(column)-\(start)-\(end)",
                    x: railEdge(railCentre(geometry.railX(column))),
                    top: start,
                    length: end - start
                )
                if column == highlightedColumn {
                    highlightedVerticals.append(vertical)
                } else {
                    verticals.append(vertical)
                }
            }

            // An ancestor rail passes straight through the row, but only while that ancestor still has
            // a later child. Once its branch has ended, the rail stops rather than running on through
            // the descendants of the last child.
            let ancestorLimit = spec.parentColumn ?? Int.max
            for (column, continues) in spec.ancestorContinues.enumerated()
            where continues && column < ancestorLimit {
                append(column, from: top, to: bottom)
            }

            if let parentColumn = spec.parentColumn {
                let parentX = railCentre(geometry.railX(parentColumn))
                let armEndX = railEdge(railCentre(spec.indentWidth - armGap))
                let travel = armEndX - parentX

                let elbowCentre: CGFloat?
                switch spec.elbow {
                case .none:
                    elbowCentre = nil
                case .at(let y):
                    elbowCentre = railCentre(y)
                case .rowCentre:
                    elbowCentre = railCentre(height / 2)
                }

                if let elbowCentre, elbowCentre > 0, elbowCentre < height, travel > 0.5 {
                    let radius = snap(min(cornerRadius, elbowCentre, travel))
                    let curveStartY = elbowCentre - radius
                    // The straight rail runs down to the curve, then continues past the elbow only
                    // when a later sibling still draws this column.
                    append(parentColumn, from: top, to: curveStartY)
                    if spec.parentBarContinues {
                        append(parentColumn, from: curveStartY, to: bottom)
                    }
                    let path = CommentTreeElbowPath(
                        parentX: parentX,
                        curveStartY: curveStartY,
                        elbowY: elbowCentre,
                        armEndX: armEndX,
                        radius: radius
                    )
                    if parentColumn == highlightedColumn {
                        highlightedElbow = path
                    } else {
                        elbow = path
                    }
                } else if spec.parentBarContinues {
                    append(parentColumn, from: top, to: bottom)
                }
            }

            if let trunk = spec.trunk {
                // Snapped too: the trunk's own start is the one rail end the reader can see.
                let start = snap(trunk.startY(in: height))
                let vertical = CommentTreeVertical(
                    id: "trunk",
                    x: railEdge(railCentre(geometry.railX(trunk.column))),
                    top: start,
                    length: bottom - start
                )
                if trunk.highlighted {
                    highlightedVerticals.append(vertical)
                } else {
                    verticals.append(vertical)
                }
            }
        }

        self.verticals = verticals
        self.highlightedVerticals = highlightedVerticals
        self.elbow = elbow
        self.highlightedElbow = highlightedElbow
    }
}

/// The quarter arc from the parent rail into the row's text, and its horizontal arm.
@available(iOS 17.0, *)
private struct CommentTreeElbowShape: Shape {
    let elbow: CommentTreeElbowPath

    func path(in rect: CGRect) -> Path {
        var path = Path()
        let radius = elbow.radius
        // Cubic control offset that turns the joint into a circular quarter arc.
        let control = radius * 0.552_284_75

        path.move(to: CGPoint(x: elbow.parentX, y: elbow.curveStartY))
        path.addCurve(
            to: CGPoint(x: elbow.parentX + radius, y: elbow.elbowY),
            control1: CGPoint(x: elbow.parentX, y: elbow.curveStartY + control),
            control2: CGPoint(x: elbow.parentX + radius - control, y: elbow.elbowY)
        )
        path.addLine(to: CGPoint(x: elbow.armEndX, y: elbow.elbowY))
        return path
    }
}
