import SwiftUI

/// Publishes the panel's scroll controls to the comment tree. A class keeps its closures stable
/// while the panel body re-evaluates.
@available(iOS 17.0, *)
final class PlayerPanelScroller {
    /// Jump to a named target where an exact offset is unavailable (iOS 17).
    var scrollToID: ((String, UnitPoint) -> Void)?
    /// Move to an exact offset (iOS 18).
    var scrollToOffset: ((CGFloat) -> Void)?
    var collapseRange: CGFloat = 0
    var contentOffset: CGFloat = 0
    private var rowAnchors: [String: CGFloat] = [:]

    func setAnchor(_ contentY: CGFloat, for id: String) {
        rowAnchors[id] = contentY
    }

    func resetAnchors() {
        rowAnchors.removeAll(keepingCapacity: true)
    }

    /// Brings a row that is above the visible content to `clearance` points below the top.
    @discardableResult
    func scrollToAnchor(_ id: String, clearance: CGFloat) -> Bool {
        guard let contentY = rowAnchors[id] else { return false }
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
