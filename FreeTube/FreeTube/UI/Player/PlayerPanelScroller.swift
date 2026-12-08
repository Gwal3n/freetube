import SwiftUI

/// The expanded player owns the single scroll view that hosts the comment tree. The tree knows
/// which comment a folded branch collapses into, but not how to reach that row in the panel's
/// scroll view, so the panel publishes its controls here.
///
/// Keeping this as a reference type matters: the panel body re-evaluates while its content
/// offset moves, and a fresh closure in the environment on every pass would invalidate the
/// whole comment tree during an ordinary scroll.
@available(iOS 17.0, *)
final class PlayerPanelScroller {
    /// Jump to a named scroll target. Used where an exact pixel offset is unavailable (iOS 17).
    var scrollToID: ((String, UnitPoint) -> Void)?
    /// Move to an exact content offset. Installed on iOS 18 so a folded branch can clear the
    /// sticky comments heading without a spacer that changes the row's layout.
    var scrollToOffset: ((CGFloat) -> Void)?
    /// Scroll distance consumed by collapsing the expanded player into its compact surface.
    /// Comment rows are measured inside the padding that counteracts this collapse, so the
    /// offset that lifts a row to the top of the panel has to include it.
    var collapseRange: CGFloat = 0
    /// Distance the panel has scrolled, header collapse included. Row anchors are measured in
    /// the same content space the padding above holds still, so subtracting this range from it
    /// leaves the content top the reader can actually see.
    var contentOffset: CGFloat = 0
    /// Each comment row's top in the panel's content space. The tree reports these as it lays
    /// out; only the row being folded is read, so no view observes the collection.
    private var rowAnchors: [String: CGFloat] = [:]

    func setAnchor(_ contentY: CGFloat, for id: String) {
        rowAnchors[id] = contentY
    }

    func resetAnchors() {
        rowAnchors.removeAll(keepingCapacity: true)
    }

    /// Bring a row, measured in the panel's content coordinate space, to `clearance` points
    /// below the top of the panel, but only while it sits above the visible content. Returns
    /// false when no pixel-offset control is installed, so the caller can fall back to a named
    /// target.
    @discardableResult
    func scrollToAnchor(_ id: String, clearance: CGFloat) -> Bool {
        guard let contentY = rowAnchors[id] else { return false }
        // A row the reader can already see keeps them where they are.
        guard contentY < max(0, contentOffset - collapseRange) + clearance else { return true }
        guard let scrollToOffset = scrollToOffset else { return false }
        scrollToOffset(max(0, collapseRange + contentY - clearance))
        return true
    }

    func scroll(toID id: String, anchor: UnitPoint) {
        scrollToID?(id, anchor)
    }
}

@available(iOS 17.0, *)
private struct PlayerPanelScrollerKey: EnvironmentKey {
    static let defaultValue: PlayerPanelScroller? = nil
}

@available(iOS 17.0, *)
extension EnvironmentValues {
    var playerPanelScroller: PlayerPanelScroller? {
        get { self[PlayerPanelScrollerKey.self] }
        set { self[PlayerPanelScrollerKey.self] = newValue }
    }
}

/// Binds an exact scroll offset to the panel on iOS 18. The binding is captured rather than the
/// `ScrollPosition` value itself: a folded branch sets the offset inside its own animation
/// transaction, and a captured value would only mutate a copy.
@available(iOS 17.0, *)
struct PlayerPanelScrollOffsetBridge: ViewModifier {
    let scroller: PlayerPanelScroller

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            PlayerPanelScrollPositionBody(scroller: scroller, content: content)
        } else {
            content
        }
    }
}

@available(iOS 18.0, *)
private struct PlayerPanelScrollPositionBody<Content: View>: View {
    let scroller: PlayerPanelScroller
    let content: Content

    @State private var position = ScrollPosition()

    var body: some View {
        content
            .scrollPosition($position)
            .onAppear {
                let binding = $position
                scroller.scrollToOffset = { offset in
                    var current = binding.wrappedValue
                    current.scrollTo(y: offset)
                    binding.wrappedValue = current
                }
            }
            .onDisappear {
                scroller.scrollToOffset = nil
            }
    }
}
