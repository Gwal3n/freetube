import SwiftUI
import UIKit

/// Vertical rail pieces run this far past their row's edges. Neighbouring pieces then overlap by a
/// point instead of meeting exactly, so antialiasing cannot leave a light seam or a doubled edge at
/// a row boundary or an elbow. The rails are opaque, so the overlap draws the same colour.
private let railSeamOverlap: CGFloat = 1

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
/// The rails are strokes measured from the row itself (`GeometryReader`), so they always have a
/// height to draw into, even inside a lazy stack.
@available(iOS 17.0, *)
struct CommentTreeRails: View {
    static let lineWidth: CGFloat = 1
    /// Opaque, not translucent. Where two rails meet or overlap, translucent strokes stack their alpha
    /// and the join reads as a heavier line. Opaque strokes draw to the same colour wherever they sit.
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

    /// Rails are snapped to whole pixels before they are stroked. A 1 pt line drawn between pixels
    /// covers its edge pixels only partly, so two pieces of rail that overlap at a join each darken
    /// the other's soft edges and the join reads as a slightly bolder, thicker segment. Snapped, the
    /// stroke covers whole pixels, and overlapping pieces land on exactly the same ones.
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        GeometryReader { proxy in
            let pixelScale = max(displayScale, 1)
            ZStack(alignment: .topLeading) {
                CommentTreeRailShape(
                    spec: spec,
                    onlyColumn: nil,
                    cornerRadius: Self.cornerRadius,
                    armGap: Self.armGap,
                    pixelScale: pixelScale
                )
                .stroke(Self.lineColor, style: Self.strokeStyle)

                if let column = spec.highlightedColumn {
                    CommentTreeRailShape(
                        spec: spec,
                        onlyColumn: column,
                        cornerRadius: Self.cornerRadius,
                        armGap: Self.armGap,
                        pixelScale: pixelScale
                    )
                    .stroke(Self.highlightedLineColor, style: Self.strokeStyle)
                }

                if let trunk = spec.trunk {
                    CommentTreeTrunkShape(
                        x: spec.geometry.railX(trunk.column),
                        startY: trunk.startY(in: proxy.size.height),
                        pixelScale: pixelScale
                    )
                    .stroke(
                        trunk.highlighted ? Self.highlightedLineColor : Self.lineColor,
                        style: Self.strokeStyle
                    )
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// Butt caps: the overlap above does the joining, so caps stay flat rather than adding ends.
    private static var strokeStyle: StrokeStyle {
        StrokeStyle(lineWidth: lineWidth, lineCap: .butt, lineJoin: .round)
    }
}

/// The rail lines for one row, or only one column of them. The highlighted column is painted with
/// the same geometry as the base drawing, so the highlight lies on the existing line.
@available(iOS 17.0, *)
private struct CommentTreeRailShape: Shape {
    let spec: CommentTreeRailSpec
    /// Draw only this column. nil draws every column.
    let onlyColumn: Int?
    let cornerRadius: CGFloat
    let armGap: CGFloat
    /// Pixels per point, so every rail lands on the pixel grid.
    let pixelScale: CGFloat

    func path(in rect: CGRect) -> Path {
        var path = Path()
        let height = rect.height
        guard height > 0.5 else { return path }

        func snap(_ value: CGFloat) -> CGFloat {
            (value * pixelScale).rounded() / pixelScale
        }

        let geometry = spec.geometry
        let top = -railSeamOverlap
        let bottom = height + railSeamOverlap
        func includes(_ column: Int) -> Bool { onlyColumn == nil || onlyColumn == column }

        // An ancestor rail passes straight through the row, but only while that ancestor still has a
        // later child. Once its branch has ended, the rail stops rather than running on through the
        // descendants of the last child.
        let ancestorLimit = spec.parentColumn ?? Int.max
        for (column, continues) in spec.ancestorContinues.enumerated()
        where continues && column < ancestorLimit && includes(column) {
            let x = snap(geometry.railX(column))
            path.move(to: CGPoint(x: x, y: top))
            path.addLine(to: CGPoint(x: x, y: bottom))
        }

        guard let parentColumn = spec.parentColumn, includes(parentColumn) else { return path }
        let parentX = snap(geometry.railX(parentColumn))
        let armEndX = snap(spec.indentWidth - armGap)
        let travel = armEndX - parentX

        let elbowY: CGFloat?
        switch spec.elbow {
        case .none:
            elbowY = nil
        case .at(let y):
            elbowY = snap(y)
        case .rowCentre:
            elbowY = snap(height / 2)
        }

        // The parent rail and its elbow are one subpath. The curve starts vertical, so the joint
        // strokes as a single 1 pt line instead of a cap and seam where two subpaths meet.
        if let elbowY, elbowY > 0, elbowY < height, travel > 0.5 {
            let radius = min(cornerRadius, elbowY, travel)
            // Cubic control offset that turns the joint into a circular quarter arc.
            let control = radius * 0.552_284_75
            let curveStartY = elbowY - radius

            path.move(to: CGPoint(x: parentX, y: top))
            path.addLine(to: CGPoint(x: parentX, y: curveStartY))
            path.addCurve(
                to: CGPoint(x: parentX + radius, y: elbowY),
                control1: CGPoint(x: parentX, y: curveStartY + control),
                control2: CGPoint(x: parentX + radius - control, y: elbowY)
            )
            path.addLine(to: CGPoint(x: armEndX, y: elbowY))

            if spec.parentBarContinues {
                // Continues past this row to a later sibling. It starts a point above the elbow's
                // start, so it overlaps the vertical instead of meeting it at one point.
                path.move(to: CGPoint(x: parentX, y: curveStartY - railSeamOverlap))
                path.addLine(to: CGPoint(x: parentX, y: bottom))
            }
        } else if spec.parentBarContinues {
            path.move(to: CGPoint(x: parentX, y: top))
            path.addLine(to: CGPoint(x: parentX, y: bottom))
        }

        return path
    }
}

@available(iOS 17.0, *)
private struct CommentTreeTrunkShape: Shape {
    let x: CGFloat
    let startY: CGFloat
    let pixelScale: CGFloat

    func path(in rect: CGRect) -> Path {
        var path = Path()
        guard startY < rect.height else { return path }
        // Snapped like the elbow's rail, so the two overlap on the same pixel column and the join
        // cannot pick up a soft, darker edge.
        let snappedX = (x * max(pixelScale, 1)).rounded() / max(pixelScale, 1)
        path.move(to: CGPoint(x: snappedX, y: startY))
        path.addLine(to: CGPoint(x: snappedX, y: rect.height + railSeamOverlap))
        return path
    }
}
