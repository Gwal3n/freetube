import SwiftUI

@available(iOS 17.0, *)
struct CommentsSection: View {
    static let collapseAnchorID = "playerCommentsHeading"

    let countText: String?
    let onCollapseRequested: (@escaping () -> Void) -> Void
    @State private var model: CommentsViewModel
    /// Collapsed and unloaded by default. Showing the header does not load the comment tree.
    @State private var isExpanded = false
    @State private var collapseAfterScroll = false
    @State private var expandedReplyCommentIDs: Set<String> = []
    /// Replies whose own branch is folded away. Tapping the rail beside a reply toggles this,
    /// which hides only that comment's descendants and leaves its siblings in place.
    @State private var collapsedReplyIDs: Set<String> = []
    @State private var isHeadingPinned = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(PlayerStateManager.self) private var player
    @AppStorage("showFeaturedCommentPreview") private var showsFeaturedCommentPreview = false
    @AppStorage("featuredCommentsNearPlaybackOnly") private var featuredCommentsNearPlaybackOnly = false
    @AppStorage("autoLoadMoreComments") private var autoLoadMoreComments = true
    @AppStorage("openCommentAuthorChannels") private var openCommentAuthorChannels = false
    /// Only the top-level spine below a parent avatar needs this: with avatars hidden the parent's
    /// text starts at the row's leading edge, so a rail at the avatar column would run through it.
    /// Reply-row guides are drawn either way — the reply indent always reserves the avatar column.
    @AppStorage("showCommentAuthorPhotos") private var showsCommentAuthorPhotos = true
    @AppStorage("pinCommentsHeading") private var pinCommentsHeading = false
    @State private var hiddenAuthors = HiddenCommentAuthorsStore.shared

    /// Horizontal distance between adjacent reply rails. Wider than the reply avatar so the
    /// circles of consecutive nesting levels keep a small gap.
    private let treeStep: CGFloat = 26
    /// Visual nesting is capped here; deeper replies branch off the last rail like YouTube.
    private let maxVisualDepth = 3
    /// Leading inset of a top-level comment's content, which is also the origin of the tree.
    private let commentLeadingInset: CGFloat = 16

    /// Centre of the first rail: under the top-level avatar, which every reply column steps from.
    private var treeFirstRailX: CGFloat { CommentRow.avatarSize(isReply: false) / 2 }
    /// Vertical centre of a reply avatar inside its row, used for the elbow's height.
    private var replyAvatarCenterY: CGFloat {
        CommentRow.replyVerticalPadding + CommentRow.avatarSize(isReply: true) / 2
    }
    /// Vertical centre of a reply's author line. With avatars hidden the elbow must meet the
    /// handle itself, which sits above the avatar centre the guide otherwise aims at.
    private var replyAuthorLineCenterY: CGFloat {
        CommentRow.replyVerticalPadding + CommentRow.authorLineHeight / 2
    }

    /// Distance from a reply guide's leading edge to that row's avatar, i.e. its indent.
    private func treeIndent(_ depth: Int) -> CGFloat {
        treeFirstRailX + CGFloat(depth) * treeStep - CommentRow.avatarSize(isReply: true) / 2
    }

    init(
        videoID: String,
        countText: String? = nil,
        onCollapseRequested: @escaping (@escaping () -> Void) -> Void
    ) {
        self.countText = countText
        self.onCollapseRequested = onCollapseRequested
        _model = State(wrappedValue: CommentsViewModel(videoID: videoID))
    }

    var body: some View {
        Group {
            if pinCommentsHeading {
                Section {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        commentsContent
                    }
                    .clipped()
                } header: {
                    // Solid black, never material: blur over the player panel looked milky.
                    // The hairline appears only once the heading is anchored at the top.
                    header
                        .background(Color.black)
                        .onGeometryChange(for: Bool.self) { proxy in
                            proxy.frame(in: .scrollView).minY <= 1
                        } action: { pinned in
                            isHeadingPinned = pinned
                        }
                        .overlay(alignment: .bottom) {
                            Rectangle()
                                .fill(Color.white.opacity(0.14))
                                .frame(height: 1)
                                .opacity(isHeadingPinned ? 1 : 0)
                                .animation(
                                    reduceMotion ? nil : .easeOut(duration: 0.15),
                                    value: isHeadingPinned
                                )
                        }
                }
            } else {
                LazyVStack(alignment: .leading, spacing: 8) {
                    header
                    commentsContent
                }
                .clipped()
            }
        }
        .background(alignment: .top) {
            GeometryReader { geometry in
                Color.clear
                    .frame(height: 44)
                    .id(Self.collapseAnchorID)
                    .preference(
                        key: PlayerCommentsAnchorPreferenceKey.self,
                        value: geometry.frame(in: .named("playerPanelContent")).minY + 44
                    )
                    .allowsHitTesting(false)
            }
        }
        .animation(reduceMotion ? nil : InterfaceMotion.content, value: model.teaserText)
        .errorToast(Bindable(model).errorState)
        .onAppear { PlayerScrollDiagnostics.shared.setCommentsExpanded(isExpanded) }
        .onChange(of: isExpanded) { _, expanded in
            PlayerScrollDiagnostics.shared.setCommentsExpanded(expanded)
        }
        .onDisappear { PlayerScrollDiagnostics.shared.setCommentsExpanded(false) }
        // Covers state restoration where the section mounts expanded. Collapsed sections remain
        // unloaded unless the user explicitly enables the featured-comment preview.
        .task(id: "\(showsFeaturedCommentPreview):\(featuredCommentsNearPlaybackOnly)") {
            if showsFeaturedCommentPreview {
                await model.loadTeaser(onlyTimed: featuredCommentsNearPlaybackOnly)
            } else if isExpanded, model.comments.isEmpty, !model.isLoading {
                await model.load()
            }
        }
    }

    @ViewBuilder
    private var commentsContent: some View {
        if showsFeaturedCommentPreview && !isExpanded {
            FeaturedCommentPreview(model: model, onlyNearPlayback: featuredCommentsNearPlaybackOnly) { commentID in
                model.focusComment(commentID)
                expandComments()
            }
        }

        if isExpanded {
            Group {
                if model.isLoading && model.comments.isEmpty {
                    CommentListPlaceholder()
                } else if model.commentsDisabled {
                    ContentUnavailableView(
                        "Comments disabled",
                        systemImage: "text.bubble",
                        description: Text("Comments are unavailable for this video.")
                    )
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                } else {
                    ForEach(visibleComments) { comment in
                        // One stable child per comment keeps the lazy stack from expanding
                        // every reply branch merely to count its rows. Zero spacing keeps the
                        // thread spine continuous; the parent row's own padding gives the gap.
                        VStack(alignment: .leading, spacing: 0) {
                            commentThread(comment)
                        }
                    }
                    if model.isLoading {
                        ProgressView()
                            .controlSize(.small)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 14)
                            .accessibilityLabel("Loading more comments")
                    } else if model.continuationToken != nil {
                        if autoLoadMoreComments {
                            Color.clear
                                .frame(height: 24)
                                .contentShape(Rectangle())
                                .onAppear { Task { await model.loadMore() } }
                                .accessibilityHidden(true)
                        } else {
                            Button {
                                Task { await model.loadMore() }
                            } label: {
                                Label("Load more comments", systemImage: "chevron.down")
                                    .font(.subheadline.weight(.medium))
                                    .frame(maxWidth: .infinity, minHeight: 44)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(ResponsiveButtonStyle())
                            .foregroundStyle(.tint)
                        }
                    }
                }
            }
            .transition(.opacity)
        }
    }

    @ViewBuilder
    private var header: some View {
        HStack(spacing: 0) {
            Button {
                toggleComments()
            } label: {
                PlayerSectionHeading(
                    title: "Comments",
                    detail: normalizedCountText,
                    isExpanded: isExpanded,
                    showsDisclosureIndicator: false
                )
            }
            .buttonStyle(ResponsiveButtonStyle())

            if isExpanded {
                sortMenu
                    .transition(.opacity)
            }

            Button {
                toggleComments()
            } label: {
                DisclosureChevron(isExpanded: isExpanded)
                    .foregroundStyle(.secondary)
                    .frame(width: MediaStyle.actionSize, height: MediaStyle.actionSize)
                    .contentShape(Circle())
            }
            .buttonStyle(ResponsiveButtonStyle())
            .accessibilityLabel(isExpanded ? "Collapse comments" : "Expand comments")
        }
        .frame(minHeight: 44)
        .padding(.horizontal)
    }

    private var sortMenu: some View {
        Menu {
            if model.sortingModes.count > 1 {
                ForEach(model.sortingModes) { mode in
                    Button {
                        expandedReplyCommentIDs.removeAll()
                        Task { await model.selectSortingMode(mode) }
                    } label: {
                        if mode.isSelected {
                            Label(sortLabel(for: mode), systemImage: "checkmark")
                        } else {
                            Text(sortLabel(for: mode))
                        }
                    }
                }
            } else {
                Text("Not available")
            }
        } label: {
            Image(systemName: "arrow.up.arrow.down")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .frame(width: MediaStyle.actionSize, height: MediaStyle.actionSize)
                .contentShape(Circle())
        }
        .buttonStyle(ResponsiveButtonStyle())
        .disabled(model.isLoading)
        .accessibilityLabel("Sort comments")
        .accessibilityValue(selectedSortingModeLabel)
    }

    private var selectedSortingModeLabel: String {
        guard let selected = model.sortingModes.first(where: \.isSelected) else { return "" }
        return sortLabel(for: selected)
    }

    private func sortLabel(for mode: CommentSortingMode) -> String {
        // YouTube's first sort is its default top-ranked ordering. Keep its token untouched;
        // only present a shorter label in our menu.
        mode.id == model.sortingModes.first?.id ? String(localized: "Best") : mode.label
    }

    private var normalizedCountText: String? {
        guard let count = countText?.trimmingCharacters(in: .whitespacesAndNewlines),
              !count.isEmpty else { return nil }
        return count
    }

    @ViewBuilder
    private func commentThread(_ comment: Comment) -> some View {
        CommentRow(
            comment: comment,
            repliesTitle: comment.replyCount > 0 && comment.replyContinuationToken != nil
                ? (expandedReplyCommentIDs.contains(comment.id)
                    ? String(localized: "Hide replies")
                    : String(localized: "View \(comment.replyCount) replies"))
                : nil,
            repliesExpanded: expandedReplyCommentIDs.contains(comment.id),
            onToggleReplies: comment.replyCount > 0 && comment.replyContinuationToken != nil
                ? { toggleReplies(for: comment) }
                : nil,
            onSeek: { player.seek(to: $0) },
            onOpenAuthor: authorAction(for: comment)
        )
        // Carry the thread's first rail from just under the parent avatar into the reply block.
        // Overlay (not background) so the guide is sized to the row rather than proposed nil.
        .overlay {
            if showsCommentAuthorPhotos,
               expandedReplyCommentIDs.contains(comment.id),
               comment.replyCount > 0,
               comment.replyContinuationToken != nil {
                ZStack(alignment: .topLeading) {
                    CommentThreadSpine(
                        x: commentLeadingInset + treeFirstRailX,
                        startY: CommentRow.topLevelVerticalPadding
                            + CommentRow.avatarSize(isReply: false) + 3
                    )
                    topLevelBranchTapTarget(comment)
                }
            }
        }

        if comment.replyCount > 0, comment.replyContinuationToken != nil {
            if expandedReplyCommentIDs.contains(comment.id) {
                Group {
                    if model.loadingReplyCommentIDs.contains(comment.id), model.repliesByCommentID[comment.id] == nil {
                        replyContinuationRow(comment: comment, isLoading: true)
                    } else {
                        let replies = (model.repliesByCommentID[comment.id] ?? [])
                            .filter { !hiddenAuthors.hides($0) }
                        // Zero spacing keeps the vertical spines unbroken between rows; each
                        // reply row supplies its own padding for visual breathing room.
                        VStack(alignment: .leading, spacing: 0) {
                            ForEach(
                                replyTreeItems(
                                    parent: comment,
                                    replies: replies,
                                    connectsToContinuation: model.replyContinuationTokens[comment.id] != nil
                                )
                            ) { node in
                                replyTreeRow(node)
                            }

                            // One control continues the thread: either the next page of replies
                            // or the in-flight request. A branch never grows its own second
                            // "read more" row, which previously sat next to this one.
                            if model.loadingReplyCommentIDs.contains(comment.id) {
                                replyContinuationRow(comment: comment, isLoading: true)
                            } else if model.replyContinuationTokens[comment.id] != nil {
                                replyContinuationRow(comment: comment, isLoading: false)
                            }
                        }
                    }
                }
                .transition(.opacity)
                .animation(
                    reduceMotion ? nil : InterfaceMotion.content,
                    value: model.repliesByCommentID[comment.id]?.count ?? 0
                )
            }
        }
    }

    private func replyTreeRow(_ node: PresentedReply) -> some View {
        let indent = treeIndent(node.depth)
        // HStack sizes from the comment; the overlay then paints rails into that concrete frame,
        // which keeps the guide's height equal to the row it belongs to.
        return HStack(alignment: .top, spacing: 0) {
            // The gutter beside a reply is empty except for rails, so it doubles as the tap
            // target for that reply's own branch. Folding a branch hides only its descendants;
            // the comment itself and its siblings stay where they are.
            replyBranchTapTarget(node)
                .frame(width: indent)
            CommentRow(
                comment: node.comment,
                isReply: true,
                horizontalPadding: 0,
                repliesTitle: node.hiddenReplyCount > 0
                    ? String(localized: "View \(node.hiddenReplyCount) replies")
                    : nil,
                repliesExpanded: false,
                onToggleReplies: node.hiddenReplyCount > 0
                    ? { setBranch(node, collapsed: false) }
                    : nil,
                onSeek: { player.seek(to: $0) },
                onOpenAuthor: authorAction(for: node.comment)
            )
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .overlay {
            ZStack(alignment: .topLeading) {
                CommentTreeGuide(
                    depth: node.depth,
                    ancestorContinues: node.ancestorContinues,
                    parentBarContinues: node.parentBarContinues,
                    step: treeStep,
                    firstRailX: treeFirstRailX,
                    indentWidth: indent,
                    // With photos hidden the elbow meets the handle; with avatars it meets the
                    // circle's centre, which sits a little lower.
                    avatarCenterY: showsCommentAuthorPhotos
                        ? replyAvatarCenterY
                        : replyAuthorLineCenterY
                )

                if showsCommentAuthorPhotos, node.hasChildren, node.depth < maxVisualDepth {
                    // Bridge the parent row from the bottom of its avatar down to its replies so
                    // the spine reads as one line instead of stopping at the avatar. Capped rows
                    // are skipped: their children branch off the rail left of the avatar, not the
                    // avatar's own column.
                    CommentThreadSpine(
                        x: indent + CommentRow.avatarSize(isReply: true) / 2,
                        startY: CommentRow.replyVerticalPadding
                            + CommentRow.avatarSize(isReply: true) + 2
                    )
                }
            }
        }
        .padding(.horizontal, commentLeadingInset)
    }

    /// The thread's single continuation control. It is laid out like a first-level reply so the
    /// last branch's rail runs into it rather than ending above an unrelated button.
    private func replyContinuationRow(comment: Comment, isLoading: Bool) -> some View {
        let indent = treeIndent(1)
        let rowVerticalPadding: CGFloat = 8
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
            .padding(.vertical, rowVerticalPadding)
        }
        .overlay {
            CommentTreeGuide(
                depth: 1,
                ancestorContinues: [],
                parentBarContinues: false,
                step: treeStep,
                firstRailX: treeFirstRailX,
                indentWidth: indent,
                avatarCenterY: rowVerticalPadding + CommentRow.authorLineHeight / 2
            )
        }
        .padding(.horizontal, commentLeadingInset)
    }

    private var visibleComments: [Comment] {
        // Read revision so hiding an author from the preview sheet refreshes this list.
        _ = hiddenAuthors.revision
        return model.commentsForDisplay.filter { !hiddenAuthors.hides($0) }
    }

    private func authorAction(for comment: Comment) -> (() -> Void)? {
        guard openCommentAuthorChannels,
              let channelID = comment.authorChannelID,
              !channelID.isEmpty else { return nil }
        return {
            player.presentChannelPreview(
                id: channelID,
                name: comment.authorName,
                thumbnailURL: comment.authorThumbnailURL
            )
        }
    }

    private func toggleReplies(for comment: Comment) {
        withAnimation(reduceMotion ? nil : InterfaceMotion.content) {
            if expandedReplyCommentIDs.contains(comment.id) {
                _ = expandedReplyCommentIDs.remove(comment.id)
            } else {
                _ = expandedReplyCommentIDs.insert(comment.id)
                Task { await model.loadReplies(for: comment) }
            }
        }
    }

    /// Collapse or restore one reply's branch. Only descendants are affected, so a collapsed
    /// branch leaves the comment itself and its siblings untouched.
    private func setBranch(_ node: PresentedReply, collapsed: Bool) {
        withAnimation(reduceMotion ? nil : InterfaceMotion.content) {
            if collapsed {
                _ = collapsedReplyIDs.insert(node.comment.id)
            } else {
                _ = collapsedReplyIDs.remove(node.comment.id)
            }
        }
    }

    /// Empty gutter beside a reply, made tappable only when the reply actually owns a branch.
    /// Tapping the tree next to a comment folds the replies that hang from it; the row itself
    /// then shows a `View N replies` control so the branch can be reopened.
    @ViewBuilder
    private func replyBranchTapTarget(_ node: PresentedReply) -> some View {
        if node.hasChildren || node.hiddenReplyCount > 0 {
            Button {
                setBranch(node, collapsed: node.hiddenReplyCount == 0)
            } label: {
                Color.clear
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(
                node.hiddenReplyCount > 0
                    ? Text("View \(node.hiddenReplyCount) replies")
                    : Text("Hide replies")
            )
        } else {
            Color.clear
        }
    }

    /// Tap target for the top-level thread's spine, kept below the avatar so the avatar button
    /// still opens the author's channel.
    private func topLevelBranchTapTarget(_ comment: Comment) -> some View {
        GeometryReader { proxy in
            let topInset = CommentRow.topLevelVerticalPadding
                + CommentRow.avatarSize(isReply: false) + 3
            Button {
                toggleReplies(for: comment)
            } label: {
                Color.clear
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .frame(
                width: CommentRow.avatarSize(isReply: false),
                height: max(proxy.size.height - topInset, 0)
            )
            .offset(x: commentLeadingInset, y: topInset)
            .accessibilityLabel("Hide replies")
        }
    }

    private struct PresentedReply: Identifiable {
        let comment: Comment
        /// Clamped visual depth; the guide draws this many vertical columns.
        let depth: Int
        /// Continuation flags for the rails above this row, columns `0 ..< depth - 1`.
        let ancestorContinues: [Bool]
        /// Whether the parent rail continues below this row to a later sibling.
        let parentBarContinues: Bool
        /// Whether this reply owns visible children, which need a spine under its avatar.
        let hasChildren: Bool
        /// Descendants hidden by a folded branch. `0` means the branch is open or has none.
        let hiddenReplyCount: Int
        var id: String { comment.id }
    }

    /// Reconstruct a conservative tree from leading mentions, then emit every child directly
    /// beneath its parent. The endpoint itself supplies only a flat reply array, so nesting comes
    /// from the leading `@mention` of each reply. Nothing here truncates a branch: the single
    /// `Load more replies` control below the thread is what continues it.
    private func replyTreeItems(
        parent: Comment,
        replies: [Comment],
        connectsToContinuation: Bool
    ) -> [PresentedReply] {
        let rootID = parent.id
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

        /// Every reply below `id`, used for the `View N replies` label on a folded branch.
        func descendantCount(of id: String) -> Int {
            (children[id] ?? []).reduce(0) { total, child in
                total + 1 + descendantCount(of: child.id)
            }
        }

        var ordered: [PresentedReply] = []
        /// `ancestorContinues` describes the rails above the rows in this group and has
        /// `clampedDepth - 1` entries: the rail a row connects to is drawn by the row itself.
        func appendChildren(of parentID: String, depth: Int, ancestorContinues: [Bool]) {
            let kids = children[parentID] ?? []
            guard !kids.isEmpty else { return }
            let clampedDepth = min(maxVisualDepth, depth)
            let isClamped = depth >= maxVisualDepth

            for (index, reply) in kids.enumerated() {
                let isLastSibling = index == kids.count - 1
                // The trailing `Load more replies` row belongs to the first level, so the last
                // first-level reply keeps its rail running down into that row.
                let continuesToControl = connectsToContinuation && depth == 1
                let hasFollowingSibling = !isLastSibling || continuesToControl
                let hasStoredChildren = !(children[reply.id] ?? []).isEmpty
                // A folded branch keeps its own row but not its descendants, so it no longer
                // needs the spine that would carry them.
                let isCollapsed = collapsedReplyIDs.contains(reply.id)
                let hasVisibleChildren = hasStoredChildren && !isCollapsed
                let hiddenReplyCount = isCollapsed ? descendantCount(of: reply.id) : 0
                ordered.append(
                    PresentedReply(
                        comment: reply,
                        depth: clampedDepth,
                        ancestorContinues: ancestorContinues,
                        // A later sibling needs this rail, so it keeps running past the elbow.
                        // Clamped replies share the parent's column with their own children,
                        // which is why their rail also continues into them.
                        parentBarContinues: hasFollowingSibling
                            || (isClamped && hasVisibleChildren),
                        hasChildren: hasVisibleChildren,
                        hiddenReplyCount: hiddenReplyCount
                    )
                )
                guard !isCollapsed else { continue }
                // Deeper rows stop adding columns once the cap is reached.
                let childAncestors = isClamped
                    ? ancestorContinues
                    : ancestorContinues + [hasFollowingSibling]
                appendChildren(of: reply.id, depth: depth + 1, ancestorContinues: childAncestors)
            }
        }
        appendChildren(of: rootID, depth: 1, ancestorContinues: [])
        return ordered
    }

    private func mentionedAuthor(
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

    private func normalizedAuthor(_ author: String) -> String {
        author
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "@"))
            .lowercased()
    }

    private func toggleComments() {
        guard !collapseAfterScroll else { return }
        if isExpanded && pinCommentsHeading && !player.playerPanelAtTop {
            // Preserve the comment tree until the heading reaches the bottom of the panel.
            // Removing it while scrolled deep inside comments leaves the scroll view beyond its
            // new content extent and flashes the canvas.
            collapseAfterScroll = true
            onCollapseRequested {
                guard collapseAfterScroll else { return }
                collapseAfterScroll = false
                setCommentsExpanded(false, animated: false)
            }
            return
        }
        setCommentsExpanded(!isExpanded, animated: !pinCommentsHeading || !isExpanded)
    }

    private func setCommentsExpanded(_ expanded: Bool, animated: Bool = true) {
        if animated {
            withAnimation(reduceMotion ? nil : InterfaceMotion.content) {
                isExpanded = expanded
            }
        } else {
            var transaction = Transaction(animation: nil)
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                isExpanded = expanded
            }
        }
        if !isExpanded { model.focusComment(nil) }
        if isExpanded && model.comments.isEmpty && !model.isLoading {
            Task { await model.load() }
        }
    }

    private func expandComments() {
        guard !isExpanded else { return }
        withAnimation(reduceMotion ? nil : InterfaceMotion.content) {
            isExpanded = true
        }
        if model.comments.isEmpty && !model.isLoading {
            Task { await model.load() }
        }
    }
}

struct PlayerCommentsAnchorPreferenceKey: PreferenceKey {
    static var defaultValue: CGFloat = 0

    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        let next = nextValue()
        if next > 0 { value = next }
    }
}

/// Static geometry keeps the expanded section stable while its first page arrives. Deliberately
/// avoids shimmer so loading does not add continuous animation beneath a playing video.
private struct CommentListPlaceholder: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            ForEach(0..<3, id: \.self) { index in
                VStack(alignment: .leading, spacing: 8) {
                    RoundedRectangle(cornerRadius: 3)
                        .fill(.quaternary)
                        .frame(width: index == 1 ? 112 : 148, height: 10)
                    RoundedRectangle(cornerRadius: 3)
                        .fill(.quaternary)
                        .frame(height: 12)
                    RoundedRectangle(cornerRadius: 3)
                        .fill(.quaternary)
                        .frame(maxWidth: index == 2 ? 210 : 280)
                        .frame(height: 12)
                    RoundedRectangle(cornerRadius: 3)
                        .fill(.quaternary)
                        .frame(width: 72, height: 10)
                }
            }
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Loading comments")
    }
}
