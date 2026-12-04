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
    /// Rail under the finger. The whole branch brightens while pressed, so a tap shows exactly
    /// which subtree it is about to fold.
    @State private var pressedRail: PressedRail?
    @State private var isHeadingPinned = false
    /// Height of the sticky comments heading, so a collapsed branch can scroll to sit just
    /// below it instead of disappearing underneath.
    @State private var pinnedHeaderHeight: CGFloat = 44
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(PlayerStateManager.self) private var player
    @Environment(\.playerPanelScroller) private var panelScroller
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

    /// Stable scroll targets for the panel-owned scroll view. Threads and replies keep separate
    /// namespaces so a comment can never collide with itself.
    private func threadScrollID(_ commentID: String) -> String {
        "commentThread-\(commentID)"
    }

    private func replyScrollID(_ commentID: String) -> String {
        "commentReply-\(commentID)"
    }

    /// Which rail columns this row actually draws, in column order. Ancestor columns exist only
    /// while their branch is open, so a column whose branch already closed must not keep a live
    /// tap target over empty gutter.
    private func drawnRailColumns(depth: Int, ancestorContinues: [Bool]) -> [Bool] {
        let parentColumn = max(depth, 1) - 1
        return (0...parentColumn).map { column in
            column == parentColumn
                || (ancestorContinues.indices.contains(column) && ancestorContinues[column])
        }
    }

    /// Leading edge of a folded branch's `View replies` control. With avatars shown it lines up
    /// with the parent's text, as in the reference; with photos hidden that column sits left of
    /// the parent rail, so the child indent is used instead. Clamped branches always use the
    /// child indent, because their children share the parent's column.
    private func collapsedLabelIndent(depth: Int) -> CGFloat {
        let childIndent = treeIndent(min(depth + 1, maxVisualDepth))
        guard showsCommentAuthorPhotos, depth < maxVisualDepth else { return childIndent }
        return treeIndent(depth)
            + CommentRow.avatarSize(isReply: true)
            + CommentRow.contentSpacing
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
                        .onGeometryChange(for: CGFloat.self) { proxy in
                            proxy.size.height
                        } action: { height in
                            if height > 0 { pinnedHeaderHeight = height }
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
                        .modifier(
                            CommentScrollTarget(
                                scrollID: threadScrollID(comment.id),
                                onContentYChange: { y in
                                    panelScroller?.setAnchor(y, for: threadScrollID(comment.id))
                                }
                            )
                        )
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
                        collapsedReplyIDs.removeAll()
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
                            + CommentRow.avatarSize(isReply: false) + 3,
                        highlighted: pressedRail?.ownerID == comment.id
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
                            ) { item in
                                replyTreeItem(item, threadParent: comment)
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
                .animation(
                    reduceMotion ? nil : InterfaceMotion.content,
                    value: collapsedReplyIDs
                )
            }
        }
    }

    @ViewBuilder
    private func replyTreeItem(_ item: ReplyTreeItem, threadParent: Comment) -> some View {
        switch item {
        case .reply(let node):
            replyTreeRow(node, threadParent: threadParent)
                .transition(.opacity)
        case .collapsedBranch(let branch):
            // The folded row grows in from the parent's indent instead of popping into place,
            // so folding a branch reads as the replies gathering into one line.
            collapsedBranchRow(branch, threadParent: threadParent)
                .transition(
                    .opacity.combined(with: .scale(scale: 0.97, anchor: .topLeading))
                )
        }
    }

    private func replyTreeRow(_ node: PresentedReply, threadParent: Comment) -> some View {
        let indent = treeIndent(node.depth)
        let avatarSize = CommentRow.avatarSize(isReply: true)
        let avatarBottom = CommentRow.replyVerticalPadding + avatarSize
        // HStack sizes from the comment; the overlay then paints rails into that concrete frame,
        // which keeps the guide's height equal to the row it belongs to.
        return HStack(alignment: .top, spacing: 0) {
            // The gutter is empty apart from rails; the overlay owns its tap targets so a tap
            // maps to the rail column it landed on rather than to this row.
            Color.clear.frame(width: indent)
            CommentRow(
                comment: node.comment,
                isReply: true,
                horizontalPadding: 0,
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
                        : replyAuthorLineCenterY,
                    highlightedColumn: node.highlightedColumn
                )

                branchTapTarget(
                    owners: node.railOwnerIDs,
                    activeColumns: drawnRailColumns(
                        depth: node.depth,
                        ancestorContinues: node.ancestorContinues
                    ),
                    threadParent: threadParent
                )
                .frame(width: indent)

                if showsCommentAuthorPhotos, node.hasChildren, node.depth < maxVisualDepth {
                    // The rail under a reply's avatar carries its children, so it doubles as the
                    // control for that reply's own branch.
                    GeometryReader { proxy in
                        Button {
                            setBranch(node.comment.id, collapsed: !node.isCollapsed)
                        } label: {
                            Color.clear
                                .frame(
                                    width: avatarSize,
                                    height: max(proxy.size.height - avatarBottom, 0)
                                )
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(
                            BranchRailButtonStyle(
                                ownerID: node.comment.id,
                                column: node.depth,
                                threadID: threadParent.id,
                                pressedRail: $pressedRail
                            )
                        )
                        .offset(x: indent, y: avatarBottom)
                        .accessibilityLabel(node.isCollapsed ? "View replies" : "Hide replies")
                    }

                    // Bridge the parent row from the bottom of its avatar down to its replies so
                    // the spine reads as one line instead of stopping at the avatar. Capped rows
                    // are skipped: their children branch off the rail left of the avatar, not the
                    // avatar's own column.
                    CommentThreadSpine(
                        x: indent + avatarSize / 2,
                        startY: avatarBottom + 2,
                        highlighted: pressedRail?.ownerID == node.comment.id
                            || node.highlightedColumn == node.depth
                    )
                }
            }
        }
        .padding(.horizontal, commentLeadingInset)
        .modifier(
            CommentScrollTarget(
                scrollID: replyScrollID(node.comment.id),
                onContentYChange: { y in
                    panelScroller?.setAnchor(y, for: replyScrollID(node.comment.id))
                }
            )
        )
    }

    /// A folded branch: the single row that replaces every descendant of a reply. It sits at the
    /// child indent so the parent rail ends in an elbow, exactly like a real reply row would.
    private func collapsedBranchRow(_ branch: CollapsedBranch, threadParent: Comment) -> some View {
        let labelIndent = collapsedLabelIndent(depth: branch.depth)
        let rowVerticalPadding: CGFloat = 8
        return HStack(alignment: .top, spacing: 0) {
            Color.clear.frame(width: labelIndent)
            Button {
                setBranch(branch.comment.id, collapsed: false)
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
        .padding(.vertical, rowVerticalPadding)
        .overlay {
            ZStack(alignment: .topLeading) {
                GeometryReader { proxy in
                    CommentTreeGuide(
                        depth: branch.railOwnerIDs.count,
                        ancestorContinues: branch.ancestorContinues,
                        parentBarContinues: branch.railContinues,
                        step: treeStep,
                        firstRailX: treeFirstRailX,
                        indentWidth: labelIndent,
                        avatarCenterY: proxy.size.height / 2,
                        highlightedColumn: branch.highlightedColumn
                    )
                }

                branchTapTarget(
                    owners: branch.railOwnerIDs,
                    activeColumns: drawnRailColumns(
                        depth: branch.railOwnerIDs.count,
                        ancestorContinues: branch.ancestorContinues
                    ),
                    threadParent: threadParent
                )
                .frame(width: labelIndent)
            }
        }
        .padding(.horizontal, commentLeadingInset)
    }

    /// The thread's single continuation control. It is laid out like a first-level reply so the
    /// last branch's rail runs into it rather than ending above an unrelated button.
    private func replyContinuationRow(comment: Comment, isLoading: Bool) -> some View {
        let indent = treeIndent(1)
        let rowVerticalPadding: CGFloat = 8
        let highlightedColumn: Int? = pressedRail?.threadID == comment.id
            && pressedRail?.column == 0 ? 0 : nil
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
            ZStack(alignment: .topLeading) {
                CommentTreeGuide(
                    depth: 1,
                    ancestorContinues: [],
                    parentBarContinues: false,
                    step: treeStep,
                    firstRailX: treeFirstRailX,
                    indentWidth: indent,
                    avatarCenterY: rowVerticalPadding + CommentRow.authorLineHeight / 2,
                    highlightedColumn: highlightedColumn
                )

                branchTapTarget(
                    owners: [comment.id],
                    activeColumns: [true],
                    threadParent: comment
                )
                .frame(width: indent)
            }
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
        pressedRail = nil
        guard expandedReplyCommentIDs.contains(comment.id) else {
            withAnimation(reduceMotion ? nil : InterfaceMotion.content) {
                _ = expandedReplyCommentIDs.insert(comment.id)
            }
            Task { await model.loadReplies(for: comment) }
            return
        }
        // A thread can hold hundreds of replies, and folding it removes all of them at once.
        // Animating that removal slides every row below the thread up through the viewport in a
        // single motion, while the lazy stack keeps inserting and removing rows as they travel,
        // so the list smears and the collapsed row only settles at the end — it reads as if the
        // control flies in from the bottom. The scroll back to this comment has to commit in the
        // same transaction too: once the rows are gone the old offset sits outside the shorter
        // content. Fold the thread instantly instead. A reply's own branch keeps its animated
        // fold, because those rows are few and already on screen.
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            _ = expandedReplyCommentIDs.remove(comment.id)
            scrollToCollapsedRow(threadScrollID(comment.id))
        }
    }

    /// Collapse or restore one reply's branch. Only descendants are affected, so a collapsed
    /// branch leaves the comment itself and its siblings untouched.
    private func setBranch(_ commentID: String, collapsed: Bool) {
        pressedRail = nil
        withAnimation(reduceMotion ? nil : InterfaceMotion.content) {
            if collapsed {
                _ = collapsedReplyIDs.insert(commentID)
                scrollToCollapsedRow(replyScrollID(commentID))
            } else {
                _ = collapsedReplyIDs.remove(commentID)
            }
        }
    }

    /// A tap on one rail column folds the branch that column belongs to. The tree builder names
    /// the owner of every column, so the rail left of a reply folds that reply's whole subtree
    /// rather than the row it happens to be drawn beside. Column zero is the thread's top-level
    /// comment, which keeps using the thread's existing expand/collapse control.
    private func tapBranch(ownerID: String, threadParent: Comment) {
        pressedRail = nil
        if ownerID == threadParent.id {
            toggleReplies(for: threadParent)
        } else {
            setBranch(ownerID, collapsed: !collapsedReplyIDs.contains(ownerID))
        }
    }

    /// One tap slice per rail column, each one `treeStep` wide and centred on its rail. Slices for
    /// columns this row does not draw stay in the layout but are inert, so the gutter never folds
    /// a branch whose rail has already ended. The gutter is otherwise empty, so this never steals
    /// taps from comment content.
    private func branchTapTarget(
        owners: [String],
        activeColumns: [Bool],
        threadParent: Comment
    ) -> some View {
        GeometryReader { proxy in
            HStack(spacing: 0) {
                Color.clear.frame(width: treeFirstRailX - treeStep / 2)
                ForEach(Array(owners.enumerated()), id: \.offset) { index, ownerID in
                    if activeColumns.indices.contains(index), activeColumns[index] {
                        Button {
                            tapBranch(ownerID: ownerID, threadParent: threadParent)
                        } label: {
                            Color.clear
                                .frame(width: treeStep, height: proxy.size.height)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(
                            BranchRailButtonStyle(
                                ownerID: ownerID,
                                column: index,
                                threadID: threadParent.id,
                                pressedRail: $pressedRail
                            )
                        )
                        .accessibilityLabel(
                            collapsedReplyIDs.contains(ownerID)
                                ? Text("View replies")
                                : Text("Collapse branch")
                        )
                    } else {
                        Color.clear
                            .frame(width: treeStep, height: proxy.size.height)
                    }
                }
            }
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
            .buttonStyle(
                BranchRailButtonStyle(
                    ownerID: comment.id,
                    column: 0,
                    threadID: comment.id,
                    pressedRail: $pressedRail
                )
            )
            .frame(
                width: CommentRow.avatarSize(isReply: false),
                height: max(proxy.size.height - topInset, 0)
            )
            .offset(x: commentLeadingInset, y: topInset)
            .accessibilityLabel("Hide replies")
        }
    }

    /// Reports which rail is under the finger so the guide can brighten that whole branch while
    /// it is pressed. The button itself stays invisible: the acknowledgement is the rail's own
    /// colour, which keeps the gutter clean instead of painting a block over it.
    private struct BranchRailButtonStyle: ButtonStyle {
        let ownerID: String
        let column: Int
        let threadID: String
        @Binding var pressedRail: PressedRail?

        func makeBody(configuration: Configuration) -> some View {
            configuration.label
                .onChange(of: configuration.isPressed) { _, isPressed in
                    if isPressed {
                        pressedRail = PressedRail(
                            ownerID: ownerID,
                            column: column,
                            threadID: threadID
                        )
                    } else if pressedRail?.ownerID == ownerID,
                              pressedRail?.column == column {
                        pressedRail = nil
                    }
                }
        }
    }

    /// The rail under the finger: which comment owns the tapped column, which column it is, and
    /// which thread the row belongs to. A clamped column belongs to the first ancestor at the cap,
    /// so the owner is stable along the whole line and the column tells the guide which of that
    /// owner's rails to brighten.
    private struct PressedRail: Equatable {
        let ownerID: String
        let column: Int
        let threadID: String
    }

    private struct PresentedReply: Identifiable {
        let comment: Comment
        /// Clamped visual depth; the guide draws this many vertical columns.
        let depth: Int
        /// Continuation flags for the ancestor rails, columns `0 ..< depth - 1`.
        let ancestorContinues: [Bool]
        /// Whether the parent rail continues below this row to another row that still draws the
        /// same column (a sibling, a descendant, or a clamped ancestor's sibling).
        var parentBarContinues: Bool
        /// Whether this reply owns children, visible or folded, and so needs a branch spine.
        let hasChildren: Bool
        /// The branch below this reply is folded into a single `View replies` row.
        let isCollapsed: Bool
        /// Comment IDs owning the rail columns in this row's gutter, in column order.
        let railOwnerIDs: [String]
        /// Column to draw in the highlight colour because it belongs to the branch under the
        /// finger. `nil` when this row is not inside that branch.
        let highlightedColumn: Int?
        var id: String { comment.id }
    }

    /// A folded branch, drawn as the one row that stands in for all of a reply's descendants.
    private struct CollapsedBranch: Identifiable {
        let comment: Comment
        /// Visual depth of the comment whose children are folded away.
        let depth: Int
        /// Continuation flags for the ancestor rails, columns `0 ..< depth - 1`.
        let ancestorContinues: [Bool]
        /// Comment IDs owning the rail columns in this row's gutter, in column order.
        let railOwnerIDs: [String]
        /// Whether the folded row's rail continues below it to a later row in the same column.
        var railContinues: Bool
        /// Column to draw in the highlight colour, as for `PresentedReply`.
        let highlightedColumn: Int?
        var id: String { "collapsed-\(comment.id)" }
    }

    private enum ReplyTreeItem: Identifiable {
        case reply(PresentedReply)
        case collapsedBranch(CollapsedBranch)

        /// Visual column of the rail that connects this row to its parent. A row draws every
        /// column to its left plus this one, so it tells the previous row whether that rail is
        /// still needed.
        var parentColumn: Int {
            switch self {
            case .reply(let reply):
                return max(reply.depth, 1) - 1
            case .collapsedBranch(let branch):
                return max(branch.railOwnerIDs.count, 1) - 1
            }
        }

        var id: String {
            switch self {
            case .reply(let reply): return reply.id
            case .collapsedBranch(let branch): return branch.id
            }
        }
    }

    /// Reconstruct a conservative tree from leading mentions, then emit every child directly
    /// beneath its parent. The endpoint itself supplies only a flat reply array, so nesting comes
    /// from the leading `@mention` of each reply. Nothing here truncates a branch: the single
    /// `Load more replies` control below the thread is what continues it.
    private func replyTreeItems(
        parent: Comment,
        replies: [Comment],
        connectsToContinuation: Bool
    ) -> [ReplyTreeItem] {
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

        var ordered: [ReplyTreeItem] = []
        // Only the thread that owns the pressed rail draws its highlight. Every row inside the
        // pressed owner's subtree carries the pressed column, so the rail lights up as one line
        // from the owner's first child down to the end of the branch.
        let pressed = pressedRail?.threadID == rootID ? pressedRail : nil
        // `railOwners` names the comment that owns each rail column in this group, so a tap on a
        // rail folds that comment's branch instead of the row's own children.
        // `ancestorContinues` is inherited from the parent group and gains one entry per nesting
        // level: each entry says whether that ancestor still has a later direct child.
        // `parentInPressedSubtree` is true when `parentID` is the pressed owner or one of its
        // descendants, which is what makes the whole pressed column light up.
        func appendChildren(
            of parentID: String,
            depth: Int,
            ancestorContinues: [Bool],
            railOwners: [String],
            parentInPressedSubtree: Bool
        ) {
            let kids = children[parentID] ?? []
            guard !kids.isEmpty else { return }
            let clampedDepth = min(maxVisualDepth, depth)
            let isClamped = depth >= maxVisualDepth
            let rowInPressedSubtree = parentInPressedSubtree || parentID == pressed?.ownerID

            for (index, reply) in kids.enumerated() {
                let isLastSibling = index == kids.count - 1
                // The trailing `Load more replies` row belongs to the first level, so the last
                // first-level reply keeps its rail running down into that row.
                let continuesToControl = connectsToContinuation && depth == 1
                let hasFollowingSibling = !isLastSibling || continuesToControl
                let hasStoredChildren = !(children[reply.id] ?? []).isEmpty
                // A folded branch keeps its own row but not its descendants.
                let isCollapsed = collapsedReplyIDs.contains(reply.id)

                // Column owners for this row: the parent's columns plus the parent itself. A
                // clamped row reuses the parent's column, so the column is owned by the first
                // ancestor that reached the cap, not by whichever comment happens to sit one
                // level above the row. Keeping that owner stable is what makes tapping any point
                // on the rail fold (and highlight) the same whole branch.
                let owners: [String]
                if isClamped {
                    owners = Array((railOwners + [parentID]).prefix(maxVisualDepth))
                } else {
                    owners = railOwners + [parentID]
                }

                // A non-clamped parent rail ends at this row's elbow unless another child of the
                // same parent follows. A clamped row is corrected below from the row order.
                let rowHighlightsPressedColumn = rowInPressedSubtree || reply.id == pressed?.ownerID

                ordered.append(
                    .reply(
                        PresentedReply(
                            comment: reply,
                            depth: clampedDepth,
                            ancestorContinues: ancestorContinues,
                            parentBarContinues: hasFollowingSibling,
                            hasChildren: hasStoredChildren,
                            isCollapsed: isCollapsed,
                            railOwnerIDs: owners,
                            highlightedColumn: rowHighlightsPressedColumn ? pressed?.column : nil
                        )
                    )
                )

                // Deeper rows stop adding columns once the cap is reached.
                let childAncestors = isClamped
                    ? ancestorContinues
                    : ancestorContinues + [hasFollowingSibling]
                let childParentInPressedSubtree = rowInPressedSubtree || reply.id == pressed?.ownerID

                guard !isCollapsed else {
                    // The folded branch is one row in its children's place. Its gutter keeps the
                    // child columns so the parent rail still ends in an elbow.
                    let childOwners: [String]
                    if isClamped {
                        childOwners = Array((owners + [reply.id]).prefix(maxVisualDepth))
                    } else {
                        childOwners = owners + [reply.id]
                    }
                    ordered.append(
                        .collapsedBranch(
                            CollapsedBranch(
                                comment: reply,
                                depth: clampedDepth,
                                ancestorContinues: childAncestors,
                                railOwnerIDs: childOwners,
                                railContinues: false,
                                highlightedColumn: childParentInPressedSubtree
                                    ? pressed?.column
                                    : nil
                            )
                        )
                    )
                    continue
                }

                appendChildren(
                    of: reply.id,
                    depth: depth + 1,
                    ancestorContinues: childAncestors,
                    railOwners: owners,
                    parentInPressedSubtree: childParentInPressedSubtree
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

        // A clamped row shares its parent column with its children and with its deeper clamped
        // relatives, so its rail has to reach whichever row still draws that column next. The
        // sibling that continues it can belong to an ancestor several levels up, which
        // per-branch flags kept missing and left a hole at the third indent. Deriving it from the
        // emitted order is gap-free: a row draws every column left of its parent rail plus that
        // rail, so the next row needs the column exactly when its own parent column is at least
        // this deep.
        for index in ordered.indices {
            let parentColumn = ordered[index].parentColumn
            let nextParentColumn = index + 1 < ordered.count
                ? ordered[index + 1].parentColumn
                : (connectsToContinuation ? 0 : -1)
            switch ordered[index] {
            case .reply(var reply):
                // Only clamped rows need the lookahead. A non-clamped row's parent rail must not
                // run into its own children, which is exactly what the lookahead would do.
                if reply.depth >= maxVisualDepth {
                    reply.parentBarContinues = nextParentColumn >= parentColumn
                }
                ordered[index] = .reply(reply)
            case .collapsedBranch(var branch):
                branch.railContinues = nextParentColumn >= parentColumn
                ordered[index] = .collapsedBranch(branch)
            }
        }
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

    /// Bring a folded branch's own row to the top of the panel. The scroll view belongs to the
    /// player, so the request goes through the coordinator it publishes. Only folding scrolls:
    /// expanding reveals rows below the row the reader just tapped, so leaving the offset alone
    /// keeps that row where they expect it.
    private func scrollToCollapsedRow(_ id: String) {
        let clearance = pinCommentsHeading ? pinnedHeaderHeight : 0
        if panelScroller?.scrollToAnchor(id, clearance: clearance) == true {
            return
        }
        // iOS 17 has no way to set an arbitrary scroll offset. Fall back to the row's named
        // target, which at least puts the folded row at the top of the panel.
        panelScroller?.scroll(toID: id, anchor: .top)
    }
}

/// Reports where a comment row sits in the panel's content space. The offset is stable while
/// the panel scrolls, so this fires when the tree's layout changes rather than on every scroll
/// tick, and a folded branch can look up the row it has to lift without a layout-changing
/// spacer above it.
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
