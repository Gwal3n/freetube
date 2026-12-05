import Foundation

/// Geometry shared by the comment tree. Every rail, elbow and tap target is placed from these
/// values, so the rows and the lines drawn for them cannot drift apart.
enum CommentTreeMetrics {
    /// Horizontal distance between adjacent rails. Wider than the reply avatar, so the circles of
    /// consecutive nesting levels keep a small gap.
    static let step: CGFloat = 26
    /// Visual nesting is capped here. Deeper replies share the last rail, as on YouTube.
    static let maxVisualDepth = 3
    /// Leading inset of a top-level comment, which is also the origin of the tree.
    static let leadingInset: CGFloat = 16
    /// Vertical padding of a folded branch's label and of the "Load more replies" control.
    static let branchRowVerticalPadding: CGFloat = 8

    /// Centre of the first rail, under the top-level avatar that every reply column steps from.
    static var firstRailX: CGFloat { CommentRow.avatarSize(isReply: false) / 2 }

    /// Centre of a rail column, measured from the tree's leading edge.
    static func railX(_ column: Int) -> CGFloat {
        firstRailX + CGFloat(column) * step
    }

    /// Distance from a row's leading edge to its text. For a reply, that is also its avatar's left edge.
    static func indent(column: Int) -> CGFloat {
        railX(column) - CommentRow.avatarSize(isReply: true) / 2
    }

    /// Leading edge of a folded branch's "View replies" label. With avatars shown it lines up with
    /// the parent's text; with avatars hidden it sits one column in.
    static func collapsedLabelIndent(depth: Int, showsAvatars: Bool) -> CGFloat {
        let childIndent = indent(column: min(depth + 1, maxVisualDepth))
        guard showsAvatars, depth < maxVisualDepth else { return childIndent }
        return indent(column: depth) + CommentRow.avatarSize(isReply: true) + CommentRow.contentSpacing
    }

    /// Where a reply's elbow meets the row: the centre of its avatar, or of its author line when
    /// avatars are hidden.
    static func replyElbowY(showsAvatars: Bool) -> CGFloat {
        showsAvatars
            ? CommentRow.replyVerticalPadding + CommentRow.avatarSize(isReply: true) / 2
            : CommentRow.replyVerticalPadding + CommentRow.authorLineHeight / 2
    }

    /// Where the "Load more replies" elbow meets its row: the centre of its first line.
    static var continuationElbowY: CGFloat {
        branchRowVerticalPadding + CommentRow.authorLineHeight / 2
    }

    /// Where a trunk starts below a parent's avatar, a few points under the circle.
    static func trunkTopBelowAvatar(isReply: Bool) -> CGFloat {
        isReply
            ? CommentRow.replyVerticalPadding + CommentRow.avatarSize(isReply: true) + 2
            : CommentRow.topLevelVerticalPadding + CommentRow.avatarSize(isReply: false) + 3
    }

    /// Stable scroll anchors. Threads and replies have separate namespaces, so a comment can never
    /// collide with itself.
    static func threadScrollID(_ commentID: String) -> String { "commentThread-\(commentID)" }
    static func replyScrollID(_ commentID: String) -> String { "commentReply-\(commentID)" }
}

/// The rail under the finger: the thread it belongs to, the comment that owns it, and its column.
struct CommentTreeHighlight: Equatable {
    let threadID: String
    let ownerID: String
    let column: Int
}

/// One row of a reply tree, already flattened into display order.
struct CommentTreeRow: Identifiable {
    enum Kind {
        /// A reply, drawn with its own avatar or text and its rails.
        case reply
        /// A folded branch, drawn as the single "View replies" line that stands in for its replies.
        case collapsed
    }

    let kind: Kind
    let comment: Comment
    /// Visual depth, clamped to `CommentTreeMetrics.maxVisualDepth`. A collapsed row carries the
    /// depth of the comment it folds.
    let depth: Int
    /// The comment owning each rail column in this row's gutter, outermost first. The last entry is
    /// the parent, so the parent rail runs down `parentColumn`.
    let railOwnerIDs: [String]
    /// Whether each ancestor column still has later children, so its rail runs past this row.
    let ancestorContinues: [Bool]
    /// Whether the parent rail keeps running below this row to a later row in the same column.
    var parentBarContinues: Bool
    /// Replies only: whether this reply has children, visible or folded.
    let hasChildren: Bool
    /// Replies only: whether this reply's branch is folded.
    let isCollapsed: Bool
    /// The column drawn in the highlight colour, because it belongs to the branch under the finger.
    let highlightedColumn: Int?

    var id: String {
        kind == .reply ? comment.id : "collapsed-\(comment.id)"
    }

    /// Column of this row's parent rail.
    var parentColumn: Int { max(railOwnerIDs.count, 1) - 1 }

    /// Which gutter columns this row draws a rail in. A column whose branch has ended stays inert,
    /// so it never keeps a live tap target over empty gutter.
    var activeColumns: [Bool] {
        (0...parentColumn).map { column in
            column == parentColumn
                || (ancestorContinues.indices.contains(column) && ancestorContinues[column])
        }
    }
}

/// Builds the display order of one comment's reply tree. Pure: no views, so the structure can be
/// reasoned about, and tested, apart from the drawing.
enum CommentTreeLayout {
    /// Rebuilds a conservative tree from the leading `@mention` of each reply, because the endpoint
    /// returns a flat array, then emits every child directly beneath its parent. Nothing here
    /// truncates a branch: the single "Load more replies" control below the thread continues it.
    static func rows(
        parent: Comment,
        replies: [Comment],
        connectsToContinuation: Bool,
        collapsedIDs: Set<String>,
        highlight: CommentTreeHighlight?
    ) -> [CommentTreeRow] {
        let rootID = parent.id
        let maxDepth = CommentTreeMetrics.maxVisualDepth
        // Only the thread that owns the pressed rail draws its highlight.
        let pressed = highlight?.threadID == rootID ? highlight : nil

        var latestCommentIDByAuthor = [normalizedAuthor(parent.authorName): rootID]
        var children: [String: [Comment]] = [:]
        for reply in replies {
            let mentionedParentID = mentionedAuthor(
                in: reply.bodyText,
                candidates: latestCommentIDByAuthor.keys
            ).flatMap { latestCommentIDByAuthor[$0] }
            children[mentionedParentID ?? rootID, default: []].append(reply)
            latestCommentIDByAuthor[normalizedAuthor(reply.authorName)] = reply.id
        }

        var ordered: [CommentTreeRow] = []

        // `railOwners` names the comment owning each rail column, so a tap on a rail folds that
        // comment's branch. `ancestorContinues` gains one entry per nesting level. The highlight
        // flags say whether a row sits in the pressed owner's subtree, so the whole pressed rail
        // lights up as one line.
        func appendChildren(
            of parentID: String,
            depth: Int,
            ancestorContinues: [Bool],
            railOwners: [String],
            parentInPressedSubtree: Bool
        ) {
            let kids = children[parentID] ?? []
            guard !kids.isEmpty else { return }
            let clampedDepth = min(maxDepth, depth)
            let isClamped = depth >= maxDepth
            let rowInPressedSubtree = parentInPressedSubtree || parentID == pressed?.ownerID

            for (index, reply) in kids.enumerated() {
                let isLastSibling = index == kids.count - 1
                // The trailing "Load more replies" control belongs to the first level, so the last
                // first-level reply keeps its rail running down into it.
                let continuesToControl = connectsToContinuation && depth == 1
                let hasFollowingSibling = !isLastSibling || continuesToControl
                let hasStoredChildren = !(children[reply.id] ?? []).isEmpty
                let isCollapsed = collapsedIDs.contains(reply.id)

                // A clamped row reuses the parent's column, so that column stays owned by the first
                // ancestor that reached the cap. Keeping that owner stable makes any point on the
                // rail fold the same branch.
                let owners: [String] = isClamped
                    ? Array((railOwners + [parentID]).prefix(maxDepth))
                    : railOwners + [parentID]

                let replyInPressedSubtree = rowInPressedSubtree || reply.id == pressed?.ownerID

                ordered.append(
                    CommentTreeRow(
                        kind: .reply,
                        comment: reply,
                        depth: clampedDepth,
                        railOwnerIDs: owners,
                        ancestorContinues: ancestorContinues,
                        parentBarContinues: hasFollowingSibling,
                        hasChildren: hasStoredChildren,
                        isCollapsed: isCollapsed,
                        highlightedColumn: replyInPressedSubtree ? pressed?.column : nil
                    )
                )

                // Deeper rows stop adding columns once the cap is reached.
                let childAncestors = isClamped
                    ? ancestorContinues
                    : ancestorContinues + [hasFollowingSibling]

                guard !isCollapsed else {
                    // The folded branch is one row in place of its children. Its gutter keeps the
                    // child columns, so the parent rail still ends in an elbow.
                    let childOwners: [String] = isClamped
                        ? Array((owners + [reply.id]).prefix(maxDepth))
                        : owners + [reply.id]
                    ordered.append(
                        CommentTreeRow(
                            kind: .collapsed,
                            comment: reply,
                            depth: clampedDepth,
                            railOwnerIDs: childOwners,
                            ancestorContinues: childAncestors,
                            parentBarContinues: false,
                            hasChildren: false,
                            isCollapsed: true,
                            highlightedColumn: replyInPressedSubtree ? pressed?.column : nil
                        )
                    )
                    continue
                }

                appendChildren(
                    of: reply.id,
                    depth: depth + 1,
                    ancestorContinues: childAncestors,
                    railOwners: owners,
                    parentInPressedSubtree: replyInPressedSubtree
                )
            }
        }

        appendChildren(
            of: rootID,
            depth: 1,
            ancestorContinues: [],
            railOwners: [],
            parentInPressedSubtree: false
        )

        // A clamped row shares its parent column with its children, so its rail has to reach
        // whichever row still draws that column next. Deriving that from the emitted order is
        // gap-free: each row draws every column left of its parent rail plus that rail, so the next
        // row needs the column exactly when its own parent column is at least this deep.
        for index in ordered.indices {
            let parentColumn = ordered[index].parentColumn
            let nextParentColumn = index + 1 < ordered.count
                ? ordered[index + 1].parentColumn
                : (connectsToContinuation ? 0 : -1)
            // Only clamped replies and folded rows need the lookahead. A non-clamped parent rail
            // must not run into its own children.
            if ordered[index].kind == .collapsed || ordered[index].depth >= maxDepth {
                ordered[index].parentBarContinues = nextParentColumn >= parentColumn
            }
        }
        return ordered
    }

    private static func mentionedAuthor(
        in text: String,
        candidates: Dictionary<String, String>.Keys
    ) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.first == "@" else { return nil }
        let mentionText = trimmed.dropFirst().lowercased()
        return candidates.sorted { $0.count > $1.count }.first { candidate in
            guard mentionText.hasPrefix(candidate) else { return false }
            let boundary = mentionText.dropFirst(candidate.count).first
            return boundary == nil
                || boundary?.isWhitespace == true
                || boundary == ":"
                || boundary == ","
        }
    }

    private static func normalizedAuthor(_ author: String) -> String {
        author
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "@"))
            .lowercased()
    }
}
