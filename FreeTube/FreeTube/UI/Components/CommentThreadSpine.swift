import SwiftUI

/// A single vertical rail that carries a thread's spine from a top-level comment into its reply
/// block.
///
/// Reply rows draw their own subtree spines inside `CommentTreeGuide`, so this view only bridges
/// the top-level row: from below its avatar to its first reply. The rail is drawn from a concrete
/// row height (`GeometryReader`), so it cannot be laid out at zero height, and its butt cap meets
/// the child row's rail exactly instead of overlapping it.
@available(iOS 17.0, *)
struct CommentThreadSpine: View {
    /// Rail centre, measured from the view's leading edge.
    let x: CGFloat
    /// Distance from the top of the view to where the rail becomes visible, placing it just under
    /// the parent avatar instead of through it.
    let startY: CGFloat

    var body: some View {
        GeometryReader { proxy in
            CommentThreadSpineShape(x: x, startY: startY)
                .stroke(
                    CommentTreeGuide.lineColor,
                    style: StrokeStyle(lineWidth: CommentTreeGuide.lineWidth, lineCap: .butt)
                )
                .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

@available(iOS 17.0, *)
private struct CommentThreadSpineShape: Shape {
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
