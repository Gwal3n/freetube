import Observation

/// Interaction state shared by every reply tree under one video's comments: which threads are open,
/// which branches are folded, and which rail is under the finger. `CommentsSection` owns it, so a
/// sort change can reset all of it at once.
@available(iOS 17.0, *)
@Observable
final class CommentTreeState {
    /// Top-level comments whose reply thread is open.
    private(set) var expandedThreadIDs: Set<String> = []
    /// Replies whose own branch is folded away. Only their descendants are hidden; the reply and
    /// its siblings stay where they are.
    private(set) var collapsedBranchIDs: Set<String> = []
    /// The rail under the finger. The whole branch brightens while pressed, so a tap shows exactly
    /// which subtree it is about to fold.
    var pressedRail: CommentTreeHighlight?

    func isThreadExpanded(_ commentID: String) -> Bool {
        expandedThreadIDs.contains(commentID)
    }

    func isBranchCollapsed(_ commentID: String) -> Bool {
        collapsedBranchIDs.contains(commentID)
    }

    func setThread(_ commentID: String, expanded: Bool) {
        if expanded {
            expandedThreadIDs.insert(commentID)
        } else {
            expandedThreadIDs.remove(commentID)
        }
    }

    func setBranch(_ commentID: String, collapsed: Bool) {
        if collapsed {
            collapsedBranchIDs.insert(commentID)
        } else {
            collapsedBranchIDs.remove(commentID)
        }
    }

    func reset() {
        expandedThreadIDs.removeAll()
        collapsedBranchIDs.removeAll()
        pressedRail = nil
    }
}
