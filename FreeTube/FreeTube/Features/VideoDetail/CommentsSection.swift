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
    /// Open threads and folded branches. Owned here so a sort change can reset every thread at once.
    @State private var tree = CommentTreeState()
    @State private var isHeadingPinned = false
    /// Height of the sticky comments heading, so a folded branch can scroll to sit just below it
    /// instead of disappearing underneath.
    @State private var pinnedHeaderHeight: CGFloat = 44
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(PlayerStateManager.self) private var player
    @AppStorage("showFeaturedCommentPreview") private var showsFeaturedCommentPreview = false
    @AppStorage("featuredCommentsNearPlaybackOnly") private var featuredCommentsNearPlaybackOnly = false
    @AppStorage("autoLoadMoreComments") private var autoLoadMoreComments = true
    @AppStorage("pinCommentsHeading") private var pinCommentsHeading = false
    @State private var hiddenAuthors = HiddenCommentAuthorsStore.shared

    init(
        videoID: String,
        countText: String? = nil,
        onCollapseRequested: @escaping (@escaping () -> Void) -> Void
    ) {
        self.countText = countText
        self.onCollapseRequested = onCollapseRequested
        _model = State(wrappedValue: CommentsViewModel(videoID: videoID))
    }

    private var scrollClearance: CGFloat {
        pinCommentsHeading ? pinnedHeaderHeight : 0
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
                        // One stable child per comment keeps the lazy stack from expanding every
                        // reply branch merely to count its rows.
                        CommentThreadView(
                            comment: comment,
                            model: model,
                            tree: tree,
                            scrollClearance: scrollClearance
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
                        tree.reset()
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

    private var visibleComments: [Comment] {
        // Read revision so hiding an author from the preview sheet refreshes this list.
        _ = hiddenAuthors.revision
        return model.commentsForDisplay.filter { !hiddenAuthors.hides($0) }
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
