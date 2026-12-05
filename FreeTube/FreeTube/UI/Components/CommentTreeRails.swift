import SwiftUI
import UIKit

enum CommentTreeElbow {
    case none
    case at(CGFloat)
    case rowCentre
}

enum CommentTreeTrunkStart {
    case y(CGFloat)
    /// A distance above the bottom edge of the row, where the trunk hangs from the thumbs-up row.
    case contentBottom(inset: CGFloat)
}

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

struct CommentTreeRailSpec {
    var geometry: CommentTreeGeometry
    /// Distance from the row's leading edge to its text. The elbow stops just short of it.
    var indentWidth: CGFloat = 0
    var ancestorContinues: [Bool] = []
    var parentColumn: Int? = nil
    var parentBarContinues = false
    var elbow: CommentTreeElbow = .none
    var highlightedColumn: Int? = nil
    var trunk: CommentTreeTrunk? = nil
}

/// Draws one row's rails. The straight pieces are filled to the pixel grid rather than stroked: a
/// stroked 1 pt rail that lands between pixels is antialiased, so two pieces that meet darken each
/// other's edges and the join reads as bent. Filled, overlapping pieces cover identical pixels.
@available(iOS 17.0, *)
struct CommentTreeRails: View {
    static let lineWidth: CGFloat = 1
    /// Opaque, never translucent: overlapping translucent strokes stack their alpha.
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

    private static var strokeStyle: StrokeStyle {
        StrokeStyle(lineWidth: lineWidth, lineCap: .butt, lineJoin: .round)
    }
}

private struct CommentTreeVertical: Identifiable {
    let id: String
    let x: CGFloat
    let top: CGFloat
    let length: CGFloat
}

private struct CommentTreeElbowPath {
    let parentX: CGFloat
    let curveStartY: CGFloat
    let elbowY: CGFloat
    let armEndX: CGFloat
    let radius: CGFloat
}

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
            func snap(_ value: CGFloat) -> CGFloat {
                (value * scale).rounded() / scale
            }
            func railCentre(_ value: CGFloat) -> CGFloat {
                snap(value - lineWidth / 2) + lineWidth / 2
            }
            func railEdge(_ centre: CGFloat) -> CGFloat {
                snap(centre - lineWidth / 2)
            }

            let geometry = spec.geometry
            // Both ends run past the row, so neighbouring rows overlap in solid pixels.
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
                // Snapped too: the trunk's start is the one rail end the reader can see.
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

@available(iOS 17.0, *)
private struct CommentTreeElbowShape: Shape {
    let elbow: CommentTreeElbowPath

    func path(in rect: CGRect) -> Path {
        var path = Path()
        let radius = elbow.radius
        // Turns the joint into a circular quarter arc.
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
