import SwiftUI

/// Draws the single rail that carries a top-level comment's spine from below its avatar into the
/// reply block underneath it.
///
/// The first reply row starts its own parent rail at the same column, so this segment only needs
/// to bridge the parent row's lower half; painting it as a background sized to the row keeps the
/// two pieces joined when the row's height changes.
@available(iOS 17.0, *)
struct CommentRootSpine: View {
    /// Rail centre, measured from the view's leading edge.
    let x: CGFloat
    /// Distance from the top of the view to where the rail becomes visible, placing it just under
    /// the parent avatar instead of through it.
    let startY: CGFloat

    var body: some View {
        Canvas { context, size in
            guard startY < size.height else { return }
            var rail = Path()
            rail.move(to: CGPoint(x: x, y: max(startY, 0)))
            rail.addLine(to: CGPoint(x: x, y: size.height))
            context.stroke(
                rail,
                with: .color(CommentTreeGuide.lineColor),
                style: StrokeStyle(lineWidth: CommentTreeGuide.lineWidth, lineCap: .butt)
            )
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
