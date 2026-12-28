import SwiftUI
import UIKit

@available(iOS 17.0, *)
struct ChannelScreen: View {
    @State private var model: ChannelViewModel
    @State private var blocklist = VideoBlocklist.shared
    @State private var pagerState = ChannelPagerState()
    @State private var videoSort: ChannelVideoSort = .newest
    @State private var videoSearchText = ""
    @State private var isVideoSearchPresented = false
    @State private var showingGroupPicker = false
    @AppStorage("showChannelShortsTab") private var showShortsTab = true
    @AppStorage("showChannelLiveTab") private var showLiveTab = true
    @AppStorage("showChannelPlaylistsTab") private var showPlaylistsTab = true
    @AppStorage("showChannelAboutTab") private var showAboutTab = true

    private static let pagerSpace = "channelPager"
    @Environment(PlayerStateManager.self) private var player
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let prefetchLookahead = 5

    init(channelID: String) {
        _model = State(wrappedValue: ChannelViewModel(channelID: channelID))
    }

    var body: some View {
        ZStack(alignment: .top) {
            MediaStyle.pageBackground.ignoresSafeArea()

            if let details = model.details {
                pager(details)
                header(details)
                if pagerState.showsNavigationTitle {
                    navigationBarBackdrop
                }
            } else if model.isLoading {
                ChannelProfilePlaceholder(headerOffset: pagerState.headerOffset)
            } else {
                ContentUnavailableView {
                    Label(
                        model.initialLoadFailed ? "Unable to Load Channel" : "Channel Not Loaded",
                        systemImage: model.initialLoadFailed ? "wifi.exclamationmark" : "person.crop.circle"
                    )
                } actions: {
                    Button("Try Again") { Task { await model.load() } }
                        .buttonStyle(.bordered)
                }
            }

            if isVideoSearchPresented {
                Color.clear
                    .frame(width: 0, height: 0)
                    .searchable(
                        text: $videoSearchText,
                        isPresented: $isVideoSearchPresented,
                        placement: .navigationBarDrawer(displayMode: .always),
                        prompt: "Search channel"
                    )
            }
        }
        .navigationTitle(pagerState.showsNavigationTitle ? (model.details?.channel.name ?? "") : "")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: isVideoSearchPresented) { _, active in
            if !active { videoSearchText = "" }
        }
        .onChange(of: videoSearchText) { _, text in
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  pagerState.selectedTab != .videos else { return }
            selectTab(.videos)
        }
        .toolbar {
            channelActionsToolbar
        }
        .toolbarBackground(.hidden, for: .navigationBar)
        .toolbarColorScheme(.dark, for: .navigationBar)
        .task { await model.load() }
        .onChange(of: model.details?.channel.id, initial: true) { _, _ in
            if let channel = model.details?.channel { RecentChannel.record(channel) }
        }
        .onChange(of: currentTabs) { _, tabs in
            pagerState.updateTabs(tabs)
        }
        .sheet(isPresented: $showingGroupPicker) {
            if let channel = model.details?.channel, channel.isSubscribed {
                ChannelGroupPickerSheet(channel: channel)
            }
        }
        .task(id: videoSort) {
            guard model.details != nil, videoSort != .newest else { return }
            await model.loadVideos(sort: videoSort)
        }
        .errorToast(Bindable(model).errorState)
    }

    private var navigationBarBackdrop: some View {
        Color.clear
            .frame(maxWidth: .infinity)
            .frame(height: 0)
            .background(MediaStyle.pageBackground.ignoresSafeArea(edges: .top))
            .allowsHitTesting(false)
    }

    // MARK: - Pager bridge

    private var currentTabs: [ChannelProfileTab] {
        model.details.map(availableTabs(for:)) ?? []
    }

    private var pagerSelection: Binding<String?> {
        Binding(
            get: { pagerState.selectedTab.id },
            set: { newValue in
                guard let newValue,
                      let tab = ChannelProfileTab(rawValue: newValue),
                      tab != pagerState.selectedTab else { return }
                pagerState.selectedTab = tab
            }
        )
    }

    // MARK: - Pager

    private func pager(_ details: ChannelDetails) -> some View {
        let tabs = availableTabs(for: details)

        return ScrollView(.horizontal) {
            LazyHStack(spacing: 0) {
                ForEach(tabs) { tab in
                    page(details, tab: tab)
                        .containerRelativeFrame(.horizontal)
                        .id(tab.id)
                }
            }
            .scrollTargetLayout()
            .background {
                GeometryReader { geometry in
                    Color.clear.preference(
                        key: ChannelPagerOffsetKey.self,
                        value: -geometry.frame(in: .named(Self.pagerSpace)).minX
                    )
                }
            }
        }
        .scrollTargetBehavior(.paging)
        .scrollPosition(id: pagerSelection)
        .scrollIndicators(.hidden)
        .modifier(HiddenTopScrollEdgeEffect())
        .coordinateSpace(name: Self.pagerSpace)
        .background {
            GeometryReader { geometry in
                Color.clear.preference(key: ChannelPageWidthKey.self, value: geometry.size.width)
            }
        }
        .onPreferenceChange(ChannelPagerOffsetKey.self) { value in
            if #unavailable(iOS 18.0) { pagerState.pagerOffset = value }
        }
        .onPreferenceChange(ChannelPageWidthKey.self) { value in
            if #unavailable(iOS 18.0) { pagerState.pageWidth = value }
        }
        .modifier(PagerScrollGeometry(state: pagerState))
        .onChange(of: pagerState.isPagingActive) { _, active in
            if active { pagerState.alignPages(currentTabs, excluding: pagerState.selectedTab) }
        }
    }

    private func page(_ details: ChannelDetails, tab: ChannelProfileTab) -> some View {
        ScrollView(.vertical) {
            VStack(spacing: 0) {
                Color.clear.frame(height: pagerState.headerTotalHeight + ChannelProfileMetrics.contentTopInset)
                channelContent(details, tab: tab)
                    .frame(
                        maxWidth: .infinity,
                        minHeight: ChannelPagerState.minimumPageContentHeight(
                            viewport: pagerState.pageViewportHeight, tabBar: pagerState.tabBarHeight,
                            topInset: ChannelProfileMetrics.contentTopInset
                        ),
                        alignment: .topLeading
                    )
            }
            .background {
                GeometryReader { geometry in
                    Color.clear.preference(
                        key: ChannelPageOffsetKey.self,
                        value: [tab.id: -geometry.frame(in: .named(Self.pageSpace(tab))).minY]
                    )
                }
            }
            .background {
                PullRefreshRing(
                    placement: .enclosingScrollView,
                    topOffset: pagerState.headerTotalHeight + ChannelProfileMetrics.contentTopInset / 2
                ) {
                    await model.refresh(activeSort: tab == .videos ? videoSort : .newest)
                }
                .allowsHitTesting(false)
            }
        }
        .scrollDismissesKeyboard(.immediately)
        .contentMargins(
            .top,
            max(0, pagerState.headerTotalHeight - pagerState.headerOffset),
            for: .scrollIndicators
        )
        .modifier(HiddenTopScrollEdgeEffect())
        .coordinateSpace(name: Self.pageSpace(tab))
        .onPreferenceChange(ChannelPageOffsetKey.self) { offsets in
            if #unavailable(iOS 18.0) {
                pagerState.pageOffsets.merge(offsets) { _, new in new }
            }
        }
        .modifier(PageScrollGeometry { pagerState.handlePageScroll(tab: tab, offset: $0) })
        .modifier(PageScrollAlignment(request: pagerState.pageScrollTargets[tab.id]))
    }

    private static func pageSpace(_ tab: ChannelProfileTab) -> String {
        "channelPage-\(tab.id)"
    }

    // MARK: - Header

    private func header(_ details: ChannelDetails) -> some View {
        VStack(spacing: 0) {
            ChannelProfileHeader(
                channel: details.channel,
                statsText: channelStats(details.channel),
                headerOffset: pagerState.headerOffset,
                onToggleSubscribe: { Task { await model.toggleSubscribe() } },
                onManageGroups: { showingGroupPicker = true },
                onUnsubscribe: { Task { await model.toggleSubscribe() } }
            )
            .background {
                GeometryReader { geometry in
                    Color.clear.preference(
                        key: ChannelHeaderHeightKey.self,
                        value: geometry.size.height
                    )
                }
            }
            ChannelProfileTabBar(
                tabs: availableTabs(for: details),
                selectedTab: pagerState.selectedTab,
                pagePosition: pagerState.pagePosition,
                reduceMotion: reduceMotion,
                onSelect: { selectTab($0) }
            )
                .background {
                    GeometryReader { geometry in
                        Color.clear.preference(
                            key: ChannelTabBarHeightKey.self,
                            value: geometry.size.height
                        )
                    }
                }
        }
        .background(MediaStyle.pageBackground)
        .offset(y: -pagerState.headerOffset)
        .onPreferenceChange(ChannelHeaderHeightKey.self) { pagerState.headerContentHeight = $0 }
        .onPreferenceChange(ChannelTabBarHeightKey.self) { pagerState.tabBarHeight = $0 }
    }

    @ToolbarContentBuilder
    private var channelActionsToolbar: some ToolbarContent {
        if let channel = model.details?.channel,
           let url = channelURL(channel) {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    ShareLink(item: url) {
                        Label("Share channel", systemImage: "square.and.arrow.up")
                    }
                    Button {
                        UIPasteboard.general.url = url
                    } label: {
                        Label("Copy channel link", systemImage: "link")
                    }
                    Link(destination: url) {
                        Label("Open in browser", systemImage: "safari")
                    }
                    Divider()
                    Button {
                        if blocklist.blocks(channel) {
                            blocklist.unblock(channel)
                        } else {
                            blocklist.block(channel)
                        }
                    } label: {
                        Label(blocklist.blocks(channel) ? "Unblock channel" : "Block channel",
                              systemImage: blocklist.blocks(channel) ? "hand.raised.slash" : "hand.raised")
                    }
                } label: {
                    Image(systemName: "square.and.arrow.up")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(pagerState.showsNavigationTitle ? Color.primary : Color.white)
                }
                .accessibilityLabel("Channel actions")
            }
        }
        ToolbarItem(placement: .topBarTrailing) {
            Button {
                if pagerState.selectedTab != .videos {
                    selectTab(.videos, animated: false)
                }
                isVideoSearchPresented = true
            } label: {
                Image(systemName: "magnifyingglass")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(pagerState.showsNavigationTitle ? Color.primary : Color.white)
            }
            .accessibilityLabel("Search channel")
        }
    }

    // MARK: - Tabs

    private func availableTabs(for details: ChannelDetails) -> [ChannelProfileTab] {
        var tabs: [ChannelProfileTab] = [.videos]
        if showShortsTab, !blocklist.hideShorts,
           (!details.shorts.items.isEmpty || details.shorts.continuationToken != nil) {
            tabs.append(.shorts)
        }
        if showLiveTab, !details.directs.items.isEmpty { tabs.append(.live) }
        if showPlaylistsTab { tabs.append(.playlists) }
        if showAboutTab { tabs.append(.about) }
        return tabs
    }

    private func selectTab(_ tab: ChannelProfileTab, animated: Bool = true) {
        pagerState.alignPages(currentTabs, excluding: pagerState.selectedTab)
        if animated {
            withAnimation(reduceMotion ? nil : .snappy(duration: 0.26)) {
                pagerState.selectedTab = tab
            }
        } else {
            pagerState.selectedTab = tab
        }
    }

    // MARK: - Tab content

    @ViewBuilder
    private func channelContent(_ details: ChannelDetails, tab: ChannelProfileTab) -> some View {
        switch tab {
        case .videos:
            videoSection(model.videos(for: videoSort))
        case .shorts:
            videoRows(details.shorts.items, emptyTitle: "No Shorts", kind: .shorts)
        case .live:
            videoRows(details.directs.items, emptyTitle: "No Live Videos", kind: .directs)
        case .playlists:
            playlistRows(details.playlists.items)
        case .about:
            aboutSection(details.channel, joinedText: model.joinedText)
        }
    }

    private func videoSection(_ videos: [Video]) -> some View {
        let searchQuery = videoSearchText.trimmingCharacters(in: .whitespacesAndNewlines)
        return VStack(spacing: 0) {
            HStack {
                Spacer()
                Menu {
                    Picker("Sort videos", selection: $videoSort) {
                        ForEach(ChannelVideoSort.allCases) { sort in
                            Text(sort.title).tag(sort)
                        }
                    }
                } label: {
                    Label(videoSort.title, systemImage: "arrow.up.arrow.down")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(Color.primary)
                }
                .tint(Color.primary)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)

            if !searchQuery.isEmpty {
                videoSearchResults(query: searchQuery)
            } else if videos.isEmpty,
                      (!model.hasLoadedVideos(for: videoSort) || model.isLoadingVideos(for: videoSort)) {
                MediaListPlaceholder()
                    .frame(height: 6 * (81 + MediaStyle.listRowInsets.top + MediaStyle.listRowInsets.bottom))
                    .padding(.horizontal, 16)
            } else {
                videoRows(videos, emptyTitle: "No Videos", kind: .allVideos)
            }
        }
        .task(id: videoSearchText) {
            let query = videoSearchText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !query.isEmpty else {
                model.clearVideoSearch()
                return
            }
            do { try await Task.sleep(for: .milliseconds(300)) }
            catch { return }
            guard !Task.isCancelled else { return }
            await model.searchVideos(query: query)
        }
    }

    @ViewBuilder
    private func videoSearchResults(query: String) -> some View {
        let visibleVideos = model.videoSearchResults.filter { !blocklist.blocks($0) }
        if model.isSearchingVideos || query != model.videoSearchQuery {
            ProgressView("Searching channel…")
                .frame(maxWidth: .infinity)
                .padding(.vertical, 40)
        } else if model.videoSearchFailed {
            ContentUnavailableView {
                Label("Search Unavailable", systemImage: "wifi.exclamationmark")
            } description: {
                Text("Search couldn’t be completed. Please try again.")
            } actions: {
                Button("Try Again") {
                    Task { await model.searchVideos(query: query) }
                }
                .buttonStyle(.bordered)
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 40)
            .padding(.bottom, 24)
            .fixedSize(horizontal: false, vertical: true)
        } else if visibleVideos.isEmpty && model.videoSearchResults.isEmpty {
            VStack(spacing: 0) {
                ContentUnavailableView.search(text: query)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 40)
                    .padding(.bottom, 24)
                    .fixedSize(horizontal: false, vertical: true)
                videoSearchFooter
            }
        } else if visibleVideos.isEmpty {
            ContentUnavailableView("No Unblocked Videos", systemImage: "play.rectangle")
                .frame(maxWidth: .infinity)
                .padding(.top, 40)
                .padding(.bottom, 24)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            LazyVStack(spacing: 10) {
                ForEach(Array(visibleVideos.enumerated()), id: \.element.id) { index, video in
                    VideoRow(
                        video: video,
                        accessory: .actions(offersPlayNext: true),
                        onTap: { player.load(video) }
                    )
                    .padding(.horizontal, 12)
                    .padding(.vertical, 3)
                    .onAppear {
                        prefetchVideoSearchIfNeeded(index: index, total: visibleVideos.count)
                    }
                }
                videoSearchFooter
            }
        }
    }

    @ViewBuilder
    private var videoSearchFooter: some View {
        if model.canLoadMoreVideoSearch || model.isLoadingMoreVideoSearch || model.videoSearchPaginationFailed {
            MediaPaginationFooter(
                isLoading: model.isLoadingMoreVideoSearch,
                isRetry: model.videoSearchPaginationFailed
            ) {
                Task { await model.loadMoreVideoSearch() }
            }
            .padding(.horizontal, 12)
            .onAppear {
                guard model.canLoadMoreVideoSearch, !model.videoSearchPaginationFailed else { return }
                Task { await model.loadMoreVideoSearch() }
            }
        }
    }

    private func prefetchVideoSearchIfNeeded(index: Int, total: Int) {
        guard index >= total - prefetchLookahead,
              model.canLoadMoreVideoSearch,
              !model.videoSearchPaginationFailed else { return }
        Task { await model.loadMoreVideoSearch() }
    }

    @ViewBuilder
    private func videoRows(
        _ videos: [Video],
        emptyTitle: String,
        kind: ChannelViewModel.Tab
    ) -> some View {
        let visibleVideos = videos.filter { !blocklist.blocks($0) }
        if visibleVideos.isEmpty && canLoadMore(kind: kind) {
            Button("Load more videos") {
                Task {
                    if kind == .allVideos {
                        await model.loadMoreVideos(sort: videoSort)
                    } else {
                        await model.loadMore(for: kind)
                    }
                }
            }
            .frame(maxWidth: .infinity, minHeight: 64)
        } else if visibleVideos.isEmpty {
            ContentUnavailableView(videos.isEmpty ? emptyTitle : "No Unblocked Videos", systemImage: "play.rectangle")
                .frame(maxWidth: .infinity)
                .padding(.top, 40)
                .padding(.bottom, 24)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            LazyVStack(spacing: 10) {
                ForEach(Array(visibleVideos.enumerated()), id: \.element.id) { index, video in
                    VideoRow(
                        video: video,
                        accessory: .actions(offersPlayNext: true),
                        onTap: { player.load(video) }
                    )
                    .padding(.horizontal, 12)
                    .padding(.vertical, 3)
                    .onAppear { prefetchIfNeeded(index: index, total: visibleVideos.count, kind: kind) }
                }
                if canLoadMore(kind: kind) { loadingFooter(kind: kind) }
            }
        }
    }

    @ViewBuilder
    private func playlistRows(_ playlists: [Playlist]) -> some View {
        let visiblePlaylists = playlists.filter { !blocklist.blocks($0) }
        if visiblePlaylists.isEmpty && model.canLoadMore(for: .playlists) {
            Button("Load more playlists") {
                Task { await model.loadMore(for: .playlists) }
            }
            .frame(maxWidth: .infinity, minHeight: 64)
        } else if visiblePlaylists.isEmpty {
            ContentUnavailableView("No Playlists", systemImage: "rectangle.stack")
                .frame(maxWidth: .infinity)
                .padding(.top, 40)
                .padding(.bottom, 24)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            LazyVStack(spacing: 10) {
                ForEach(Array(visiblePlaylists.enumerated()), id: \.element.id) { index, playlist in
                    NavigationLink {
                        PlaylistScreen(playlistID: playlist.id)
                    } label: {
                        PlaylistRow(playlist: playlist)
                    }
                    .buttonStyle(.plain)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 3)
                    .onAppear { prefetchIfNeeded(index: index, total: visiblePlaylists.count, kind: .playlists) }
                }
                if model.canLoadMore(for: .playlists) { loadingFooter(kind: .playlists) }
            }
        }
    }

    private func aboutSection(_ channel: Channel, joinedText: String?) -> some View {
        VStack(alignment: .leading, spacing: 22) {
            VStack(alignment: .leading, spacing: 8) {
                Text("About").appFont(.title3, weight: .semibold)
                Text(aboutDescription(for: channel))
                    .appFont(.body)
                    .textSelection(.enabled)
            }
            Divider()
            VStack(alignment: .leading, spacing: 14) {
                if let handle = channel.handle, !handle.isEmpty {
                    aboutRow(title: "Handle", value: handle, systemImage: "at")
                }
                if let subscribers = channel.subscriberCount {
                    aboutRow(title: "Subscribers", value: formattedCount(subscribers), systemImage: "person.2")
                }
                if let videos = channel.videoCount {
                    aboutRow(title: "Videos", value: formattedCount(videos), systemImage: "play.rectangle")
                }
                if let joined = joinedDateValue(joinedText) {
                    aboutRow(title: "Joined", value: joined, systemImage: "calendar")
                }
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func joinedDateValue(_ text: String?) -> String? {
        guard let raw = text?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        if let range = raw.range(of: #"^Joined\s+"#, options: [.regularExpression, .caseInsensitive]) {
            let remainder = raw[range.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
            return remainder.isEmpty ? raw : remainder
        }
        return raw
    }

    private func aboutRow(title: String, value: String, systemImage: String) -> some View {
        LabeledContent {
            Text(value).foregroundStyle(.secondary)
        } label: {
            Label(title, systemImage: systemImage)
        }
    }

    private func aboutDescription(for channel: Channel) -> String {
        let description = channel.descriptionText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return description.isEmpty ? "This channel has not provided a description." : description
    }

    // MARK: - Pagination

    private func prefetchIfNeeded(index: Int, total: Int, kind: ChannelViewModel.Tab) {
        guard index >= total - prefetchLookahead else { return }
        Task {
            if kind == .allVideos {
                await model.loadMoreVideos(sort: videoSort)
            } else {
                await model.loadMore(for: kind)
            }
        }
    }

    private func canLoadMore(kind: ChannelViewModel.Tab) -> Bool {
        kind == .allVideos
            ? model.canLoadMoreVideos(sort: videoSort)
            : model.canLoadMore(for: kind)
    }

    private func loadingFooter(kind: ChannelViewModel.Tab) -> some View {
        ProgressView("Loading more…")
            .controlSize(.small)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 20)
            .onAppear {
                Task {
                    if kind == .allVideos {
                        await model.loadMoreVideos(sort: videoSort)
                    } else {
                        await model.loadMore(for: kind)
                    }
                }
            }
    }

    // MARK: - Formatting

    private func channelStats(_ channel: Channel) -> String {
        var values: [String] = []
        if let subscribers = channel.subscriberCount {
            if subscribers >= 1_000 {
                values.append("\(formattedCount(subscribers)) subscribers")
            } else if subscribers == 1 {
                values.append(String(localized: "1 subscriber"))
            } else {
                values.append(String(localized: "\(subscribers) subscribers"))
            }
        }
        if let videos = channel.videoCount {
            if videos >= 1_000 {
                values.append("\(formattedCount(videos)) videos")
            } else {
                values.append(String(localized: "\(videos) videos"))
            }
        }
        return values.joined(separator: " · ")
    }

    private func channelURL(_ channel: Channel) -> URL? {
        URL(string: "https://www.youtube.com/channel/\(channel.id)")
    }

    private func formattedCount(_ value: Int) -> String {
        if value >= 1_000_000_000 { return String(format: "%.1fB", Double(value) / 1_000_000_000) }
        if value >= 1_000_000 { return String(format: "%.1fM", Double(value) / 1_000_000) }
        if value >= 1_000 { return String(format: "%.1fK", Double(value) / 1_000) }
        return "\(value)"
    }
}

// MARK: - Scroll tracking

/// Scroll-view geometry for the tab underline.
@available(iOS 17.0, *)
private struct PagerScrollGeometry: ViewModifier {
    let state: ChannelPagerState

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content
                .onScrollGeometryChange(for: CGFloat.self) { geometry in
                    geometry.contentOffset.x + geometry.contentInsets.leading
                } action: { _, new in
                    state.pagerOffset = new
                }
                .onScrollGeometryChange(for: CGSize.self) { geometry in
                    geometry.containerSize
                } action: { _, new in
                    state.pageWidth = new.width
                    state.pageViewportHeight = new.height
                }
        } else {
            content
        }
    }
}

@available(iOS 17.0, *)
private struct PageScrollAlignment: ViewModifier {
    let request: ChannelPageScrollTarget?

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            PageScrollAlignmentBody(request: request, content: content)
        } else {
            content
        }
    }
}

@available(iOS 18.0, *)
private struct PageScrollAlignmentBody<Content: View>: View {
    let request: ChannelPageScrollTarget?
    let content: Content

    @State private var position = ScrollPosition()
    @State private var appliedToken = 0

    var body: some View {
        content
            .scrollPosition($position)
            .onAppear(perform: apply)
            .onChange(of: request) { _, _ in apply() }
    }

    private func apply() {
        guard let request, request.token > appliedToken else { return }
        appliedToken = request.token
        position.scrollTo(y: request.y)
    }
}

/// Same idea for a single page's vertical offset, which drives the header collapse.
@available(iOS 17.0, *)
private struct PageScrollGeometry: ViewModifier {
    let onScroll: (CGFloat) -> Void

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content.onScrollGeometryChange(for: CGFloat.self) { geometry in
                ChannelPagerState.normalizedPageOffset(geometry.contentOffset.y + geometry.contentInsets.top)
            } action: { _, new in
                onScroll(new)
            }
        } else {
            content
        }
    }
}

// MARK: - Preference keys

/// Live horizontal offset of the pager, which drives the underline.
struct ChannelPagerOffsetKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}

/// Width of a single page, used to turn the pager offset into a fractional page position.
struct ChannelPageWidthKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}

/// Vertical scroll offset of each page, keyed by tab id. Drives the header collapse and the
/// navigation-bar title hand-off.
struct ChannelPageOffsetKey: PreferenceKey {
    static var defaultValue: [String: CGFloat] = [:]
    static func reduce(value: inout [String: CGFloat], nextValue: () -> [String: CGFloat]) {
        value.merge(nextValue()) { _, new in new }
    }
}

struct ChannelHeaderHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

struct ChannelTabBarHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

/// iOS 26 draws a gray blur under the navigation bar where content scrolls beneath it. The
/// channel header and pinned tab bar are opaque page background, so suppress it to keep the
/// whole top region one solid color.
private struct HiddenTopScrollEdgeEffect: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.scrollEdgeEffectHidden(true, for: .top)
        } else {
            content
        }
    }
}
