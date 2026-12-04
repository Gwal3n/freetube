import SwiftUI

/// The expanded player owns the single scroll view that hosts the comment tree. The tree knows
/// which comment a folded branch collapses into, but not how to reach that row in the panel's
/// scroll view, so the panel publishes its proxy here.
///
/// Keeping this as a reference type matters: the panel body re-evaluates while its content
/// offset moves, and a fresh closure in the environment on every pass would invalidate the
/// whole comment tree during an ordinary scroll.
@available(iOS 17.0, *)
final class PlayerPanelScroller {
    var scroll: ((String, UnitPoint) -> Void)?

    func scrollTo(_ id: String, anchor: UnitPoint) {
        scroll?(id, anchor)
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
