import SwiftUI

/// Draws the single rail that carries a top-level comment's spine from below its avatar into the
/// reply block underneath it.
///
/// The first reply row starts its own parent rail in the same column, so this segment only needs
/// to bridge the parent row's lower half; painting it as an overlay sized to the row keeps the two
/// pieces joined when the row's height changes. Like `CommentTreeGuide`, it measures the row
/// instead of trusting an unspecified height, so it cannot be laid out at zero height.
@available(iOS 17.0, *)
struct CommentRootSpine: View {
    /// Rail centre, measured from the view's leading edge.
    let x: CGFloat
    /// Distance from the top of the view to where the rail becomes visible, placing it just under
    /// the parent avatar instead of through it.
    let startY: CGFloat

    var body: some View {
        GeometryReader { proxy in
            CommentRootSpineShape(x: x, startY: startY)
                .stroke(
                    CommentTreeGuide.lineColor,
                    style: StrokeStyle(lineWidth: CommentTreeGuide.lineWidth, lineCap: .round)
                )
                .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

@available(iOS 17.0, *)
private struct CommentRootSpineShape: Shape {
    let x: CGFloat
    let startY: CGFloat

    func path(in rect: CGRect) -> Path {
        var path = Path()
        guard startY < rect.height else { return path }
        path.move(to: CGPoint(x: x, y: max(startY, 0)))
        path.addLine(to: CGPoint(x: x, y: rect.height))
        return path
    }
}
