import Observation

/// Open threads, folded branches and the pressed rail. `CommentsSection` owns it, so a sort change
/// can reset all of it at once.
@available(iOS 17.0, *)
@Observable
final class CommentTreeState {
    private(set) var expandedThreadIDs: Set<String> = []
    /// Replies whose branch is folded; only their descendants are hidden.
    private(set) var collapsedBranchIDs: Set<String> = []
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
