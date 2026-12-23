import SwiftUI

/// Public playlist detail (read-only). Local playlists own editing/reordering.
@available(iOS 17.0, *)
struct PlaylistScreen: View {
    @State private var model: PlaylistViewModel
    @State private var blocklist = VideoBlocklist.shared
    @Environment(PlayerStateManager.self) private var player
    @Environment(\.openURL) private var openURL
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(AppErrorPresenter.self) private var errorPresenter
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var compactThumbnailSize: CGSize {
        MediaStyle.compactVideoThumbnailSize(for: dynamicTypeSize)
    }
    @State private var searchFieldIsActive = false
    @State private var isSavedLocally = false
    @State private var hasLocalCopy = false
    @State private var isSavingReference = false
    @State private var isCopyingPlaylist = false
    @State private var savedNotice: SavedNotice?
    @State private var savedNoticeGeneration = 0
    @State private var playlistDownloads = PlaylistDownloadCoordinator.shared
    @State private var downloads = DownloadsStore.shared
    private let localPlaylistService = LocalPlaylistService()

    private enum SavedNotice: Equatable {
        case saved
        case removed
        case copied
        case copyRemoved

        var title: LocalizedStringKey {
            switch self {
            case .saved: "Playlist saved"
            case .removed: "Playlist removed"
            case .copied: "Copy saved to Playlists"
            case .copyRemoved: "Copy removed"
            }
        }

        var systemImage: String {
            switch self {
            case .saved, .copied: "checkmark"
            case .removed: "bookmark.slash"
            case .copyRemoved: "minus.circle"
            }
        }
    }

    /// True after the user taps "More" — expands the metadata block to show the full description
    /// and every available stat (view count + video count + creator). Collapsed by default so the
    /// header stays compact and the video list isn't pushed below the fold.
    @State private var isDetailsExpanded = false
    @State private var showsNavigationTitle = false
    @State private var searchText = ""
    @State private var videoSort: LocalPlaylistVideoSort = .custom
    @State private var videoFilters = SearchVideoFilters()
    @State private var customRange: MediaFilterCustomRange?
    @AppStorage("showHistoryProgressBars") private var showHistoryProgressBars = true
    @AppStorage("incognitoEnabled") private var incognitoEnabled = false
    @AppStorage("incognitoHideWatchProgress") private var incognitoHideWatchProgress = true
    @State private var playbackProgress: [String: Double] = [:]
    @State private var watchStatuses: [String: WatchHistoryStatus] = [:]

    init(playlistID: String) {
        _model = State(wrappedValue: PlaylistViewModel(playlistID: playlistID))
    }

    private var searchQuery: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var isSearching: Bool { !searchQuery.isEmpty }

    private var isFilteringResults: Bool { isSearching || videoFilters.isActive }

    private var needsAllPlaylistPages: Bool {
        isFilteringResults || videoSort != .custom
    }

    private var remainingPagesTaskID: String {
        "\(model.details?.playlist.id ?? ""):\(searchQuery):\(needsAllPlaylistPages)"
    }

    /// Keeps the header hidden and the search toolbar styled until the search field fully closes.
    private var hidesHeaderForSearch: Bool { searchFieldIsActive || isSearching }

    private var usesSearchNavigationChrome: Bool { hidesHeaderForSearch || showsNavigationTitle }

    /// The artwork, and the skeleton that stands in for it, run beneath the transparent bar.
    private var usesImmersiveHeader: Bool {
        !hidesHeaderForSearch && (model.details != nil || model.isLoading)
    }

    private var displaysWatchProgress: Bool {
        showHistoryProgressBars && !(incognitoEnabled && incognitoHideWatchProgress)
    }

    var body: some View {
        searchablePage
    }

    private var searchablePage: some View {
        searchableBase
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    if model.details != nil {
                        PlaylistFilterMenu(
                            sort: $videoSort,
                            filters: $videoFilters,
                            includesCustomOrder: false,
                            foregroundColor: usesSearchNavigationChrome ? .primary : .white
                        ) { customRange = $0 }
                    }
                }
            }
    }

    private var searchableBase: some View {
        titledPage
            .searchable(text: $searchText, prompt: "Search playlist")
            .minimizedSearchField()
            .toolbarBackground(usesSearchNavigationChrome ? .visible : .hidden, for: .navigationBar)
            .toolbarColorScheme(usesSearchNavigationChrome ? nil : .dark, for: .navigationBar)
    }

    private var titledPage: some View {
        observedPage
            .onPreferenceChange(SearchFieldActivityKey.self) { searchFieldIsActive = $0 }
            .onPreferenceChange(PlaylistTitlePositionKey.self) { titleBottom in
                guard titleBottom.isFinite else { return }
                showsNavigationTitle = model.details != nil && titleBottom <= 0
            }
            .onChange(of: hidesHeaderForSearch) { _, _ in
                showsNavigationTitle = false
            }
            .navigationTitle(usesSearchNavigationChrome ? (model.details?.playlist.title ?? "") : "")
            .navigationBarTitleDisplayMode(.inline)
    }

    private var observedPage: some View {
        sheetPage
            .task { await model.load() }
            .task(id: remainingPagesTaskID) {
                await loadRemainingPlaylistPages()
            }
            .task(id: model.details?.playlist.id) {
                await refreshSavedState()
            }
            .onReceive(NotificationCenter.default.publisher(for: .localPlaylistsDidChange)) { _ in
                Task { await refreshSavedState() }
            }
            .task(id: watchHistoryTaskID) {
                await refreshWatchHistory()
            }
            .errorToast(Bindable(model).errorState)
    }

    private var noticedPage: some View {
        pageContent
            .overlay(alignment: .bottom) {
                if let savedNotice {
                    TransientNoticePill(
                        title: Text(savedNotice.title),
                        systemImage: savedNotice.systemImage,
                        onUndo: nil
                    )
                    .padding(.bottom, PlayerLayoutMetrics.bottomTabBarClearance + 12)
                    .allowsHitTesting(false)
                }
            }
            .animation(reduceMotion ? nil : InterfaceMotion.notice, value: savedNotice)
    }

    private var sheetPage: some View {
        noticedPage
            .sheet(item: $customRange) { range in
                customRangeSheet(range)
            }
    }

    @ViewBuilder
    private func customRangeSheet(_ range: MediaFilterCustomRange) -> some View {
        switch range {
        case .uploaded:
            SearchDateRangeSheet(range: videoFilters.customUploadedRange) { selected in
                videoFilters.customUploadedRange = selected
                videoFilters.uploaded = .custom
            }
        case .length:
            SearchNumericRangeSheet(
                kind: .duration, range: videoFilters.customLengthRange
            ) { selected in
                videoFilters.customLengthRange = selected
                videoFilters.length = .custom
            }
        case .views:
            SearchNumericRangeSheet(
                kind: .views, range: videoFilters.customViewsRange
            ) { selected in
                videoFilters.customViewsRange = selected
                videoFilters.views = .custom
            }
        }
    }

    private var pageContent: some View {
        ScrollView {
            scrollContent
        }
        .background(SearchFieldActivityReader())
        .ignoresSafeArea(.container, edges: usesImmersiveHeader ? .top : [])
        .background(MediaStyle.pageBackground)
        .coordinateSpace(name: "playlistScroll")
    }

    @ViewBuilder
    private var scrollContent: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let details = model.details {
                loadedDetails(details)
            } else if model.isLoading {
                playlistPlaceholder
            } else if model.errorState != nil {
                loadFailure
            }
        }
    }

    @ViewBuilder
    private func loadedDetails(_ details: PlaylistDetails) -> some View {
        if !hidesHeaderForSearch {
            header(details)
        }
        videosList(details)
            .padding(.top, hidesHeaderForSearch ? 16 : 0)
            .padding(.bottom, 16)
    }

    private func header(_ details: PlaylistDetails) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            artworkHeader(details)
            VStack(alignment: .leading, spacing: 14) {
                PlaylistIdentityBlock(details: details)
                if let description = details.playlist.descriptionText, !description.isEmpty {
                    PlaylistDescriptionBlock(
                        descriptionText: description,
                        isExpanded: $isDetailsExpanded
                    )
                }
                actionToolbar(details)
            }
            .padding(.top, 14)
            .padding(.bottom, 14)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var loadFailure: some View {
        ContentUnavailableView {
            Label("Unable to Load Playlist", systemImage: "wifi.exclamationmark")
        } actions: {
            Button("Try Again") { Task { await model.load() } }
                .buttonStyle(.bordered)
        }
        .frame(maxWidth: .infinity)
        .containerRelativeFrame(.vertical)
    }

    private var watchHistoryTaskID: String {
        "\(showHistoryProgressBars):\(incognitoEnabled):\(incognitoHideWatchProgress):"
            + (model.details?.videos.map(\.id).joined(separator: ",") ?? "")
    }

    private func loadRemainingPlaylistPages() async {
        guard needsAllPlaylistPages, model.details != nil else { return }
        if isSearching {
            do { try await Task.sleep(for: .milliseconds(400)) }
            catch { return }
        }
        await model.loadRemainingPages()
    }

    private func refreshSavedState() async {
        guard let id = model.details?.playlist.id else {
            isSavedLocally = false
            hasLocalCopy = false
            return
        }
        let saved = await localPlaylistService.isRemoteSaved(id: id)
        let copied = await localPlaylistService.hasLocalCopy(sourcePlaylistID: id)
        guard !Task.isCancelled, model.details?.playlist.id == id else { return }
        isSavedLocally = saved
        hasLocalCopy = copied
    }

    private func refreshWatchHistory() async {
        let ids = model.details?.videos.map(\.id) ?? []
        let summary = await PersistenceWriter.shared.watchHistorySummary(videoIDs: ids)
        playbackProgress = summary.progress
        watchStatuses = summary.statuses
    }

    private var playlistPlaceholder: some View {
        VStack(alignment: .leading, spacing: 16) {
            Rectangle()
                .fill(MediaStyle.placeholderFill)
                .aspectRatio(PlaylistArtworkHeader.aspectRatio, contentMode: .fit)
            placeholderIdentity
            placeholderActions
            placeholderRows
        }
        .modifier(SkeletonPulse())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Loading playlist")
        .allowsHitTesting(false)
    }

    private var placeholderIdentity: some View {
        VStack(alignment: .leading, spacing: 8) {
            RoundedRectangle(cornerRadius: 4)
                .fill(.quaternary)
                .frame(maxWidth: 240)
                .frame(height: 20)
            RoundedRectangle(cornerRadius: 3)
                .fill(.quaternary)
                .frame(width: 190, height: 11)
        }
        .padding(.horizontal, 16)
    }

    private var placeholderActions: some View {
        HStack(spacing: 12) {
            Capsule()
                .fill(.quaternary)
                .frame(width: 86, height: 34)
            Circle()
                .fill(.quaternary)
                .frame(width: 34, height: 34)
            Spacer(minLength: 8)
            HStack(spacing: 4) {
                ForEach(0..<3, id: \.self) { _ in
                    Circle()
                        .fill(.quaternary)
                        .frame(width: 34, height: 34)
                }
            }
        }
        .padding(.horizontal, 16)
    }

    private var placeholderRows: some View {
        VStack(spacing: 16) {
            ForEach(0..<3, id: \.self) { _ in
                HStack(spacing: MediaStyle.spacing) {
                    RoundedRectangle(cornerRadius: MediaStyle.thumbnailRadius)
                        .fill(.quaternary)
                        .frame(
                            width: compactThumbnailSize.width,
                            height: compactThumbnailSize.height
                        )
                    VStack(alignment: .leading, spacing: 9) {
                        RoundedRectangle(cornerRadius: 3)
                            .fill(.quaternary)
                            .frame(maxWidth: 170)
                            .frame(height: 12)
                        RoundedRectangle(cornerRadius: 3).fill(.quaternary).frame(width: 90, height: 9)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Color.clear
                        .frame(width: MediaStyle.actionSize, height: MediaStyle.actionSize)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
    }

    // MARK: - Artwork

    @ViewBuilder
    private func artworkHeader(_ details: PlaylistDetails) -> some View {
        PlaylistArtworkHeader(
            thumbnailURL: details.playlist.thumbnailURL ?? details.videos.first?.thumbnailURL
        )
    }

    // MARK: - Actions

    private func actionToolbar(_ details: PlaylistDetails) -> some View {
        let playable = details.videos.contains { !blocklist.blocks($0) }
        return HStack(spacing: 12) {
            playAllButton(details, playable: playable)
            shuffleButton(details, playable: playable)
            Spacer(minLength: 8)
            headerTray(details)
        }
        .padding(.horizontal)
    }

    private func playAllButton(_ details: PlaylistDetails, playable: Bool) -> some View {
        PlaylistHeaderActionButton(title: "Play", systemImage: "play.fill", style: .primary) {
            let playback = playbackDetails(for: details)
            if let first = playback.videos.first(where: { !blocklist.blocks($0) }) {
                player.loadPlaylist(playback, startAt: first)
            }
        }
        .disabled(!playable)
    }

    private func shuffleButton(_ details: PlaylistDetails, playable: Bool) -> some View {
        PlaylistHeaderActionButton(
            systemImage: "shuffle",
            accessibilityLabel: "Shuffle",
            style: .tonal
        ) {
            let playback = playbackDetails(for: details)
            if let first = playback.videos.filter({ !blocklist.blocks($0) }).randomElement() {
                player.loadPlaylist(playback, startAt: first, shuffled: true)
            }
        }
        .disabled(!playable)
    }

    private func playbackDetails(for details: PlaylistDetails) -> PlaylistDetails {
        PlaylistDetails(
            playlist: details.playlist,
            videos: videoSort.ordered(details.videos),
            continuationToken: details.continuationToken
        )
    }

    private func headerTray(_ details: PlaylistDetails) -> some View {
        HStack(spacing: 4) {
            saveButton(details)
            shareButton(details)
            downloadButton(details)
        }
    }

    private func saveButton(_ details: PlaylistDetails) -> some View {
        let isSaved = isSavedLocally || hasLocalCopy
        return Menu {
            if isSavedLocally {
                Button {
                    Task { await removeSavedFromPlaylists(details.playlist) }
                } label: {
                    Label("Remove from Playlists", systemImage: "bookmark.slash")
                }
            } else {
                Button {
                    Task { await saveToPlaylists(details) }
                } label: {
                    Label("Save to Playlists", systemImage: "bookmark")
                }
            }
            if hasLocalCopy {
                Button {
                    Task { await removeLocalCopy(details.playlist) }
                } label: {
                    Label("Remove Copy", systemImage: "minus.circle")
                }
            } else {
                Button {
                    Task { await savePlaylistCopy(details.playlist) }
                } label: {
                    Label("Save a Copy", systemImage: "square.on.square")
                }
            }
        } label: {
            Group {
                if isCopyingPlaylist {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    actionGlyph(isSaved ? "bookmark.fill" : "bookmark", height: 20)
                }
            }
            .frame(width: 34, height: 34)
            .contentShape(Rectangle())
        }
        .buttonStyle(ResponsiveButtonStyle())
        .foregroundStyle(.primary)
        .accessibilityLabel("Save")
        .accessibilityValue(isCopyingPlaylist ? "Saving" : (isSaved ? "Saved" : "Not saved"))
    }

    private func shareButton(_ details: PlaylistDetails) -> some View {
        let url = details.playlist.youtubeURL
        return Menu {
            if let url {
                ShareLink(item: url) {
                    Label("Share playlist", systemImage: "square.and.arrow.up")
                }
                Button {
                    openURL(url)
                } label: {
                    Label("Open in browser", systemImage: "safari")
                }
                Button {
                    UIPasteboard.general.string = url.absoluteString
                } label: {
                    Label("Copy URL", systemImage: "link")
                }
            }
        } label: {
            actionGlyph("square.and.arrow.up", height: 23, offsetY: -1)
                .frame(width: 34, height: 34)
                .contentShape(Rectangle())
        }
        .buttonStyle(ResponsiveButtonStyle())
        .foregroundStyle(.primary)
        .opacity(url == nil ? 0.4 : 1)
        .disabled(url == nil)
        .accessibilityLabel("Share")
    }

    private func downloadButton(_ details: PlaylistDetails) -> some View {
        let job = playlistDownloads.manifest(for: details.playlist.id)
        let isActive = job.map { [.queued, .preparing, .downloading].contains($0.status) } ?? false
        let isComplete = job.map { $0.status == .finished && isFullyDownloaded($0) } ?? false

        return PlaylistHeaderIconButton(
            systemImage: isActive ? "stop.fill" : (isComplete ? "checkmark.circle.fill" : "arrow.down.circle"),
            accessibilityLabel: downloadActionTitle(for: details.playlist.id),
            progress: isActive ? downloadProgress(job) : nil,
            glyphHeight: 21
        ) {
            if isActive {
                playlistDownloads.cancel(details.playlist.id)
            } else if job?.status == .paused {
                playlistDownloads.resume(details.playlist.id)
            } else {
                playlistDownloads.start(details, quality: UserPreferences().defaultDownloadQuality)
            }
        }
        .disabled(isComplete || (job == nil && details.videos.isEmpty && details.continuationToken == nil))
    }

    private func downloadProgress(_ job: PlaylistDownloadManifest?) -> Double? {
        guard let job, !job.videos.isEmpty else { return nil }
        let available = Set(downloads.entries.map(\.videoID))
        let completed = job.videos.filter { available.contains($0.id) }.count
        return Double(completed) / Double(job.videos.count)
    }

    /// Matches the player's save, share, and download glyph proportions in the header.
    private func actionGlyph(_ systemName: String, height: CGFloat, offsetY: CGFloat = 0) -> some View {
        Image(systemName: systemName)
            .resizable()
            .scaledToFit()
            .fontWeight(.semibold)
            .frame(height: height)
            .offset(y: offsetY)
    }

    // MARK: - Videos

    @ViewBuilder
    private func videosList(_ details: PlaylistDetails) -> some View {
        let playback = playbackDetails(for: details)
        let videos = visibleVideos(in: playback)
        if details.videos.isEmpty && !model.isLoadingMore && !model.canLoadMore && !isFilteringResults {
            ContentUnavailableView(
                "No Videos",
                systemImage: "rectangle.stack"
            )
            .padding(.vertical, 24)
        } else {
            videosStack(playback: playback, videos: videos)
        }
    }

    private func visibleVideos(in playback: PlaylistDetails) -> [Video] {
        let query = searchQuery
        let now = Date.now
        return playback.videos.filter { video in
            !blocklist.blocks(video)
                && videoFilters.includes(video, status: watchStatuses[video.id], now: now)
                && (query.isEmpty
                    || video.title.localizedStandardContains(query)
                    || video.channelName.localizedStandardContains(query))
        }
    }

    private func videosStack(playback: PlaylistDetails, videos: [Video]) -> some View {
        LazyVStack(spacing: 0) {
            if videos.isEmpty && isFilteringResults {
                emptyFilteredVideosState(query: searchQuery)
            }
            ForEach(Array(videos.enumerated()), id: \.element.id) { index, video in
                videoListRow(video, playback: playback, index: index, totalCount: videos.count)
            }
            remainingVideosIndicator(hasVideos: !videos.isEmpty)
            videosPaginationFooter
        }
    }

    private func videoListRow(
        _ video: Video,
        playback: PlaylistDetails,
        index: Int,
        totalCount: Int
    ) -> some View {
        VideoRow(
            video: video,
            accessory: .actions(offersPlayNext: true),
            playbackProgress: displaysWatchProgress ? playbackProgress[video.id] : nil,
            watchStatus: displaysWatchProgress ? watchStatuses[video.id] : nil,
            onTap: {
                player.loadPlaylist(playback, startAt: video)
            }
        )
        .padding(.leading, MediaStyle.listRowInsets.leading)
        .padding(.trailing, MediaStyle.listRowInsets.trailing)
        .padding(.vertical, MediaStyle.listRowInsets.top)
        .onAppear {
            if !needsAllPlaylistPages, index >= totalCount - 5,
               model.canLoadMore, !model.paginationFailed {
                Task { await model.loadMore() }
            }
        }
    }

    @ViewBuilder
    private func emptyFilteredVideosState(query: String) -> some View {
        if model.isSearchingPages || model.isLoadingMore
            || (model.canLoadMore && !model.paginationFailed) {
            if isSearching {
                ProgressView("Searching playlist…")
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 32)
            } else {
                ProgressView("Filtering playlist…")
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 32)
            }
        } else if model.paginationFailed {
            ContentUnavailableView(
                "Search paused",
                systemImage: "wifi.exclamationmark"
            )
            .padding(.vertical, 24)
        } else if isSearching {
            ContentUnavailableView.search(text: query)
                .padding(.vertical, 24)
        } else {
            ContentUnavailableView(
                "No matching videos",
                systemImage: "line.3.horizontal.decrease"
            )
            .padding(.vertical, 24)
        }
    }

    @ViewBuilder
    private func remainingVideosIndicator(hasVideos: Bool) -> some View {
        if needsAllPlaylistPages && model.isSearchingPages && hasVideos {
            if isSearching {
                ProgressView("Searching remaining videos…")
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 16)
            } else {
                ProgressView("Loading remaining videos…")
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 16)
            }
        }
    }

    @ViewBuilder
    private var videosPaginationFooter: some View {
        if (model.canLoadMore || model.isLoadingMore) && !model.isSearchingPages {
            if isSearching {
                Text("More playlist videos may contain matches.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, 20)
                    .padding(.top, 12)
            } else if videoFilters.isActive {
                Text("More playlist videos may match your filters.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, 20)
                    .padding(.top, 12)
            }
            MediaPaginationFooter(isLoading: model.isLoadingMore, isRetry: model.paginationFailed) {
                Task {
                    if needsAllPlaylistPages && model.paginationFailed {
                        await model.loadRemainingPages()
                    } else {
                        await model.loadMore()
                    }
                }
            }
            .onAppear {
                if !needsAllPlaylistPages, model.canLoadMore, !model.paginationFailed {
                    Task { await model.loadMore() }
                }
            }
        }
    }

    // MARK: - Actions

    private func downloadActionTitle(for playlistID: String) -> String {
        guard let job = playlistDownloads.manifest(for: playlistID) else { return "Download" }
        switch job.status {
        case .queued, .preparing, .downloading: return "Cancel download"
        case .paused: return "Resume download"
        case .finished: return isFullyDownloaded(job) ? "Downloaded" : "Retry download"
        }
    }

    private func isFullyDownloaded(_ job: PlaylistDownloadManifest) -> Bool {
        let available = Set(downloads.entries.map(\.videoID))
        return job.isPrepared && !job.videos.isEmpty
            && job.videos.allSatisfy { available.contains($0.id) }
    }

    private func saveToPlaylists(_ details: PlaylistDetails) async {
        guard !isSavingReference else { return }
        isSavingReference = true
        defer { isSavingReference = false }
        let playlist = details.playlist
        let thumbnailURL = playlist.thumbnailURL ?? details.videos.first?.thumbnailURL
        let videoCount = playlist.videoCount ?? (details.videos.isEmpty ? nil : details.videos.count)
        let saved = await localPlaylistService.saveReference(
            playlist,
            thumbnailURL: thumbnailURL,
            videoCount: videoCount
        )
        guard saved else {
            errorPresenter.present(ErrorState(message: "This playlist couldn't be saved."))
            return
        }
        isSavedLocally = true
        showSavedNotice(.saved)
    }

    private func removeSavedFromPlaylists(_ playlist: Playlist) async {
        guard !isSavingReference else { return }
        isSavingReference = true
        defer { isSavingReference = false }
        await localPlaylistService.removeRemotePlaylist(id: playlist.id)
        isSavedLocally = false
        showSavedNotice(.removed)
    }

    private func savePlaylistCopy(_ playlist: Playlist) async {
        guard !isCopyingPlaylist else { return }
        isCopyingPlaylist = true
        defer { isCopyingPlaylist = false }
        do {
            try await localPlaylistService.saveIndependentCopy(of: playlist)
            hasLocalCopy = true
            showSavedNotice(.copied)
        } catch {
            guard !(error is CancellationError) else { return }
            errorPresenter.present(ErrorState(from: error))
        }
    }

    private func removeLocalCopy(_ playlist: Playlist) async {
        guard !isCopyingPlaylist else { return }
        await localPlaylistService.removeLocalCopies(sourcePlaylistID: playlist.id)
        hasLocalCopy = false
        showSavedNotice(.copyRemoved)
    }

    private func showSavedNotice(_ notice: SavedNotice) {
        savedNoticeGeneration &+= 1
        let generation = savedNoticeGeneration
        withAnimation(reduceMotion ? nil : InterfaceMotion.notice) {
            savedNotice = notice
        }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(1600))
            guard savedNoticeGeneration == generation else { return }
            withAnimation(reduceMotion ? nil : InterfaceMotion.notice) {
                savedNotice = nil
            }
        }
    }

}
