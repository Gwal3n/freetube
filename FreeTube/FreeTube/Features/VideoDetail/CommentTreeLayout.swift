import Foundation

/// Constants shared by the comment tree, and the scroll anchors it registers.
enum CommentTreeMetrics {
    static let step: CGFloat = 26
    /// Deeper replies share the last rail.
    static let maxVisualDepth = 3
    static let leadingInset: CGFloat = 16
    static let branchRowVerticalPadding: CGFloat = 8

    static var continuationElbowY: CGFloat {
        branchRowVerticalPadding + CommentRow.authorLineHeight / 2
    }

    static func threadScrollID(_ commentID: String) -> String { "commentThread-\(commentID)" }
    static func replyScrollID(_ commentID: String) -> String { "commentReply-\(commentID)" }
}

struct CommentTreeGeometry {
    let showsAvatars: Bool

    private func marker(isReply: Bool) -> CGFloat {
        showsAvatars
            ? CommentRow.avatarSize(isReply: isReply) / 2
            : CommentRow.likeIconWidth / 2
    }

    func railX(_ column: Int) -> CGFloat {
        marker(isReply: false) + CGFloat(column) * CommentTreeMetrics.step
    }

    func indent(column: Int) -> CGFloat {
        railX(column) - marker(isReply: true)
    }

    func collapsedLabelIndent(depth: Int) -> CGFloat {
        let childIndent = indent(column: min(depth + 1, CommentTreeMetrics.maxVisualDepth))
        guard showsAvatars, depth < CommentTreeMetrics.maxVisualDepth else { return childIndent }
        return indent(column: depth) + CommentRow.avatarSize(isReply: true) + CommentRow.contentSpacing
    }

    var replyElbowY: CGFloat {
        showsAvatars
            ? CommentRow.replyVerticalPadding + CommentRow.avatarSize(isReply: true) / 2
            : CommentRow.replyVerticalPadding + CommentRow.authorLineHeight / 2
    }

    func trunkStart(isReply: Bool) -> CommentTreeTrunkStart {
        if showsAvatars {
            return .y(
                isReply
                    ? CommentRow.replyVerticalPadding + CommentRow.avatarSize(isReply: true) + 2
                    : CommentRow.topLevelVerticalPadding + CommentRow.avatarSize(isReply: false) + 3
            )
        }
        return .contentBottom(inset: isReply ? 2 : 6)
    }
}

struct CommentTreeHighlight: Equatable {
    let threadID: String
    let ownerID: String
    let column: Int
}

/// One row of a reply tree, already flattened into display order.
struct CommentTreeRow: Identifiable {
    enum Kind {
        case reply
        /// Stands in for the folded branch's replies.
        case collapsed
    }

    let kind: Kind
    let comment: Comment
    /// Visual depth, clamped to `CommentTreeMetrics.maxVisualDepth`.
    let depth: Int
    /// Comment owning each rail column, outermost first. The last one is the parent.
    let railOwnerIDs: [String]
    /// Whether each ancestor column still has a later child.
    let ancestorContinues: [Bool]
    var parentBarContinues: Bool
    let hasChildren: Bool
    let isCollapsed: Bool
    let highlightedColumn: Int?

    var id: String {
        kind == .reply ? comment.id : "collapsed-\(comment.id)"
    }

    var parentColumn: Int { max(railOwnerIDs.count, 1) - 1 }

    /// Columns with a live tap target; a column whose branch ended draws nothing there.
    var activeColumns: [Bool] {
        (0...parentColumn).map { column in
            column == parentColumn
                || (ancestorContinues.indices.contains(column) && ancestorContinues[column])
        }
    }
}

enum CommentTreeLayout {
    /// The endpoint returns a flat array, so nesting comes from each reply's leading `@mention`.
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

                // A clamped row reuses its parent's column, owned by the first ancestor at the cap.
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

                let childAncestors = isClamped
                    ? ancestorContinues
                    : ancestorContinues + [hasFollowingSibling]

                guard !isCollapsed else {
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

        // A clamped row's rail has to reach the next row that still draws that column.
        for index in ordered.indices {
            let parentColumn = ordered[index].parentColumn
            let nextParentColumn = index + 1 < ordered.count
                ? ordered[index + 1].parentColumn
                : (connectsToContinuation ? 0 : -1)
            // Only clamped replies and folded rows need the lookahead; a parent rail must not run
            // into its own children.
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
