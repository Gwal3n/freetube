import SwiftUI

/// One top-level comment and its reply tree. The rows come from `CommentTreeLayout`; this view
/// places their rails, tap targets and scroll anchors, and turns taps into fold and expand changes.
@available(iOS 17.0, *)
struct CommentThreadView: View {
    let comment: Comment
    let model: CommentsViewModel
    let tree: CommentTreeState
    /// Clearance below the top of the panel for a folded branch, so it does not slide under the
    /// pinned comments heading.
    let scrollClearance: CGFloat

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(PlayerStateManager.self) private var player
    @Environment(\.playerPanelScroller) private var panelScroller
    @AppStorage("showCommentAuthorPhotos") private var showsAvatars = true
    @AppStorage("openCommentAuthorChannels") private var openCommentAuthorChannels = false
    @State private var hiddenAuthors = HiddenCommentAuthorsStore.shared

    private var geometry: CommentTreeGeometry {
        CommentTreeGeometry(showsAvatars: showsAvatars)
    }

    private var canShowReplies: Bool {
        comment.replyCount > 0 && comment.replyContinuationToken != nil
    }

    private var isThreadExpanded: Bool {
        tree.isThreadExpanded(comment.id)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            topLevelRow
            if canShowReplies, isThreadExpanded {
                replyBlock
            }
        }
        .modifier(anchor(CommentTreeMetrics.threadScrollID(comment.id)))
    }

    // MARK: - Rows

    private var topLevelRow: some View {
        let spec = CommentTreeRailSpec(
            geometry: geometry,
            trunk: trunk(
                column: 0,
                isReply: false,
                highlighted: tree.pressedRail?.ownerID == comment.id
            )
        )
        return CommentRow(
            comment: comment,
            horizontalPadding: 0,
            repliesTitle: canShowReplies ? repliesTitle : nil,
            repliesExpanded: isThreadExpanded,
            onToggleReplies: canShowReplies ? { toggleThread() } : nil,
            onSeek: { player.seek(to: $0) },
            onOpenAuthor: authorAction(for: comment)
        )
        .overlay {
            if canShowReplies, isThreadExpanded {
                treeOverlay(spec, ownerID: comment.id)
            }
        }
        .padding(.horizontal, CommentTreeMetrics.leadingInset)
    }

    private var replyBlock: some View {
        let isLoading = model.loadingReplyCommentIDs.contains(comment.id)
        let replies = (model.repliesByCommentID[comment.id] ?? [])
            .filter { !hiddenAuthors.hides($0) }
        return Group {
            if isLoading, model.repliesByCommentID[comment.id] == nil {
                replyContinuationRow(isLoading: true)
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(replyRows(replies)) { row in
                        replyTreeItem(row)
                    }
                    if isLoading {
                        replyContinuationRow(isLoading: true)
                    } else if model.replyContinuationTokens[comment.id] != nil {
                        replyContinuationRow(isLoading: false)
                    }
                }
            }
        }
        .transition(.opacity)
        .animation(
            reduceMotion ? nil : InterfaceMotion.content,
            value: model.repliesByCommentID[comment.id]?.count ?? 0
        )
        .animation(reduceMotion ? nil : InterfaceMotion.content, value: tree.collapsedBranchIDs)
    }

    private func replyRows(_ replies: [Comment]) -> [CommentTreeRow] {
        CommentTreeLayout.rows(
            parent: comment,
            replies: replies,
            connectsToContinuation: model.replyContinuationTokens[comment.id] != nil,
            collapsedIDs: tree.collapsedBranchIDs,
            highlight: tree.pressedRail
        )
    }

    @ViewBuilder
    private func replyTreeItem(_ row: CommentTreeRow) -> some View {
        switch row.kind {
        case .reply:
            replyRow(row)
                .transition(.opacity)
        case .collapsed:
            // The folded row grows in from the parent's indent instead of popping into place.
            collapsedRow(row)
                .transition(.opacity.combined(with: .scale(scale: 0.97, anchor: .topLeading)))
        }
    }

    private func replyRow(_ row: CommentTreeRow) -> some View {
        let indent = geometry.indent(column: row.depth)
        // A clamped reply shares its parent's rail with its children, so its trunk hangs in that same
        // column. Hanging it in its own depth instead left the rail dangling one step to the right of
        // the replies that actually connect to it.
        let trunkColumn = min(row.depth, CommentTreeMetrics.maxVisualDepth - 1)
        let hasTrunk = row.hasChildren
        let trunkHighlighted = row.highlightedColumn == trunkColumn
            || tree.pressedRail?.ownerID == row.comment.id
        let spec = CommentTreeRailSpec(
            geometry: geometry,
            indentWidth: indent,
            ancestorContinues: row.ancestorContinues,
            parentColumn: row.parentColumn,
            parentBarContinues: row.parentBarContinues,
            elbow: .at(geometry.replyElbowY),
            highlightedColumn: row.highlightedColumn,
            trunk: hasTrunk
                ? trunk(column: trunkColumn, isReply: true, highlighted: trunkHighlighted)
                : nil
        )
        return HStack(alignment: .top, spacing: 0) {
            // The gutter holds only rails. The overlay owns its tap targets, so a tap maps to the
            // rail column it landed on rather than to this row.
            Color.clear.frame(width: indent)
            CommentRow(
                comment: row.comment,
                isReply: true,
                horizontalPadding: 0,
                onSeek: { player.seek(to: $0) },
                onOpenAuthor: authorAction(for: row.comment)
            )
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .overlay {
            treeOverlay(
                spec,
                ownerID: row.comment.id,
                gutterOwners: row.railOwnerIDs,
                gutterActive: row.activeColumns,
                trunkLabel: row.isCollapsed ? "View replies" : "Hide replies"
            )
        }
        .padding(.horizontal, CommentTreeMetrics.leadingInset)
        .modifier(anchor(CommentTreeMetrics.replyScrollID(row.comment.id)))
    }

    /// A folded branch: the single line that stands in for every descendant of a reply.
    private func collapsedRow(_ row: CommentTreeRow) -> some View {
        let labelIndent = geometry.collapsedLabelIndent(depth: row.depth)
        let spec = CommentTreeRailSpec(
            geometry: geometry,
            indentWidth: labelIndent,
            ancestorContinues: row.ancestorContinues,
            parentColumn: row.parentColumn,
            parentBarContinues: row.parentBarContinues,
            elbow: .rowCentre,
            highlightedColumn: row.highlightedColumn
        )
        return HStack(alignment: .top, spacing: 0) {
            Color.clear.frame(width: labelIndent)
            Button {
                setBranch(row.comment.id, collapsed: false)
            } label: {
                HStack(spacing: 4) {
                    Text("View replies")
                    DisclosureChevron(isExpanded: false)
                }
                .font(.caption.weight(.semibold))
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(ResponsiveButtonStyle())
            .foregroundStyle(.primary)
            .accessibilityLabel("View replies")
        }
        .padding(.vertical, CommentTreeMetrics.branchRowVerticalPadding)
        .overlay {
            treeOverlay(
                spec,
                ownerID: row.comment.id,
                gutterOwners: row.railOwnerIDs,
                gutterActive: row.activeColumns
            )
        }
        .padding(.horizontal, CommentTreeMetrics.leadingInset)
    }

    /// The thread's single continuation control. It is laid out like a first-level reply, so the
    /// last branch's rail runs into it rather than ending above an unrelated button.
    private func replyContinuationRow(isLoading: Bool) -> some View {
        let indent = geometry.indent(column: 1)
        let isPressed = tree.pressedRail.map { $0.threadID == comment.id && $0.column == 0 } ?? false
        let spec = CommentTreeRailSpec(
            geometry: geometry,
            indentWidth: indent,
            parentColumn: 0,
            elbow: .at(CommentTreeMetrics.continuationElbowY),
            highlightedColumn: isPressed ? 0 : nil
        )
        return HStack(alignment: .top, spacing: 0) {
            Color.clear.frame(width: indent)
            Group {
                if isLoading {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Button {
                        Task { await model.loadMoreReplies(for: comment) }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "chevron.down")
                            Text("Load more replies")
                        }
                        .font(.caption)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.primary)
                    .accessibilityLabel("Load more replies")
                }
            }
            .padding(.vertical, CommentTreeMetrics.branchRowVerticalPadding)
        }
        .overlay {
            treeOverlay(spec, ownerID: comment.id, gutterOwners: [comment.id], gutterActive: [true])
        }
        .padding(.horizontal, CommentTreeMetrics.leadingInset)
    }

    // MARK: - Trunks and tap targets

    private func trunk(column: Int, isReply: Bool, highlighted: Bool) -> CommentTreeTrunk {
        CommentTreeTrunk(
            column: column,
            start: geometry.trunkStart(isReply: isReply),
            highlighted: highlighted
        )
    }

    /// Rails and tap targets for one row, laid over the row's own frame.
    private func treeOverlay(
        _ spec: CommentTreeRailSpec,
        ownerID: String,
        gutterOwners: [String] = [],
        gutterActive: [Bool] = [],
        trunkLabel: String = "Hide replies"
    ) -> some View {
        ZStack(alignment: .topLeading) {
            CommentTreeRails(spec: spec)
            if !gutterOwners.isEmpty {
                gutterTargets(owners: gutterOwners, active: gutterActive)
            }
            if let trunk = spec.trunk {
                trunkTarget(trunk, ownerID: ownerID, label: trunkLabel)
            }
        }
    }

    /// Horizontal extent of a rail's tap target: one rail wide, centred on the rail, and kept inside
    /// the row, so a target near the leading edge never reaches past it.
    private func railSlice(_ column: Int) -> (left: CGFloat, width: CGFloat) {
        let centre = geometry.railX(column)
        let half = CommentTreeMetrics.step / 2
        let left = max(0, centre - half)
        return (left, centre + half - left)
    }

    /// One tap slice per rail column. Inactive slices get no target, so the gutter never takes taps
    /// from a branch whose rail has ended, and is otherwise empty.
    private func gutterTargets(owners: [String], active: [Bool]) -> some View {
        GeometryReader { proxy in
            ZStack(alignment: .topLeading) {
                ForEach(Array(owners.enumerated()), id: \.offset) { column, ownerID in
                    if active.indices.contains(column), active[column] {
                        let slice = railSlice(column)
                        Button {
                            tapBranch(ownerID)
                        } label: {
                            Color.clear
                                .frame(width: slice.width, height: proxy.size.height)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(railStyle(ownerID: ownerID, column: column))
                        .offset(x: slice.left)
                        .accessibilityLabel(
                            tree.isBranchCollapsed(ownerID)
                                ? Text("View replies")
                                : Text("Collapse branch")
                        )
                    }
                }
            }
        }
    }

    /// The tap target for a trunk: the stretch from its start to the bottom of the row, one rail wide.
    private func trunkTarget(_ trunk: CommentTreeTrunk, ownerID: String, label: String) -> some View {
        GeometryReader { proxy in
            let top = trunk.startY(in: proxy.size.height)
            let slice = railSlice(trunk.column)
            Button {
                tapBranch(ownerID)
            } label: {
                Color.clear
                    .frame(width: slice.width, height: max(proxy.size.height - top, 0))
                    .contentShape(Rectangle())
            }
            .buttonStyle(railStyle(ownerID: ownerID, column: trunk.column))
            .offset(x: slice.left, y: top)
            .accessibilityLabel(label)
        }
    }

    private func railStyle(ownerID: String, column: Int) -> BranchRailButtonStyle {
        BranchRailButtonStyle(ownerID: ownerID, column: column, threadID: comment.id, tree: tree)
    }

    // MARK: - Actions

    /// A tap on a rail folds the branch its owner belongs to. The owner that is this thread's own
    /// comment toggles the whole thread.
    private func tapBranch(_ ownerID: String) {
        tree.pressedRail = nil
        if ownerID == comment.id {
            toggleThread()
        } else {
            setBranch(ownerID, collapsed: !tree.isBranchCollapsed(ownerID))
        }
    }

    private func toggleThread() {
        tree.pressedRail = nil
        if isThreadExpanded {
            // Folding animates exactly as a reply branch does. The scroll to this comment is set in
            // the same transaction, so the offset matches the content once the replies have left.
            withAnimation(reduceMotion ? nil : InterfaceMotion.content) {
                tree.setThread(comment.id, expanded: false)
                scrollToFoldedRow(CommentTreeMetrics.threadScrollID(comment.id))
            }
        } else {
            withAnimation(reduceMotion ? nil : InterfaceMotion.content) {
                tree.setThread(comment.id, expanded: true)
            }
            Task { await model.loadReplies(for: comment) }
        }
    }

    /// Collapse or restore one reply's branch. Only descendants are affected.
    private func setBranch(_ commentID: String, collapsed: Bool) {
        tree.pressedRail = nil
        withAnimation(reduceMotion ? nil : InterfaceMotion.content) {
            tree.setBranch(commentID, collapsed: collapsed)
            if collapsed {
                scrollToFoldedRow(CommentTreeMetrics.replyScrollID(commentID))
            }
        }
    }

    /// Bring a folded row to the top of the panel, below the pinned heading if there is one. Only
    /// folding scrolls: expanding reveals rows below the one the reader tapped, so the offset stays.
    private func scrollToFoldedRow(_ id: String) {
        if panelScroller?.scrollToAnchor(id, clearance: scrollClearance) == true {
            return
        }
        // iOS 17 cannot set an arbitrary offset, so fall back to the row's named target.
        panelScroller?.scroll(toID: id, anchor: .top)
    }

    private func authorAction(for author: Comment) -> (() -> Void)? {
        guard openCommentAuthorChannels,
              let channelID = author.authorChannelID,
              !channelID.isEmpty else { return nil }
        return {
            player.presentChannelPreview(
                id: channelID,
                name: author.authorName,
                thumbnailURL: author.authorThumbnailURL
            )
        }
    }

    private var repliesTitle: String {
        isThreadExpanded
            ? String(localized: "Hide replies")
            : String(localized: "View \(comment.replyCount) replies")
    }

    private func anchor(_ scrollID: String) -> CommentScrollTarget {
        CommentScrollTarget(scrollID: scrollID) { y in
            panelScroller?.setAnchor(y, for: scrollID)
        }
    }
}

/// Reports where a row sits in the panel's content space. The offset is stable while the panel
/// scrolls, so this fires when the tree's layout changes rather than on every scroll tick, and a
/// folded branch can look up the row it has to lift.
@available(iOS 17.0, *)
private struct CommentScrollTarget: ViewModifier {
    let scrollID: String
    let onContentYChange: (CGFloat) -> Void

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGFloat.self) { proxy in
                proxy.frame(in: .named("playerPanelContent")).minY
            } action: { y in
                guard y.isFinite, y > 0 else { return }
                onContentYChange(y)
            }
            .id(scrollID)
    }
}

/// Makes a rail's tap target report itself as the rail under the finger while it is pressed, so the
/// branch brightens before the fold. The button itself stays invisible.
@available(iOS 17.0, *)
private struct BranchRailButtonStyle: ButtonStyle {
    let ownerID: String
    let column: Int
    let threadID: String
    let tree: CommentTreeState

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .onChange(of: configuration.isPressed) { _, isPressed in
                if isPressed {
                    tree.pressedRail = CommentTreeHighlight(
                        threadID: threadID,
                        ownerID: ownerID,
                        column: column
                    )
                } else if tree.pressedRail?.ownerID == ownerID,
                          tree.pressedRail?.column == column {
                    tree.pressedRail = nil
                }
            }
    }
}
