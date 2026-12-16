import SwiftUI

/// Public playlist detail (read-only). Local playlists own editing/reordering.
@available(iOS 17.0, *)
struct PlaylistScreen: View {
    @State private var model: PlaylistViewModel
    @State private var blocklist = VideoBlocklist.shared
    @Environment(PlayerStateManager.self) private var player
    @Environment(\.openURL) private var openURL
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    private var compactThumbnailSize: CGSize {
        MediaStyle.compactVideoThumbnailSize(for: dynamicTypeSize)
    }
    @State private var isSavedLocally = false
    @State private var isSavingLocally = false
    @State private var playlistDownloads = PlaylistDownloadCoordinator.shared
    @State private var downloads = DownloadsStore.shared
    private let localPlaylistService = LocalPlaylistService()

    /// True after the user taps "More" — expands the metadata block to show the full description
    /// and every available stat (view count + video count + creator). Collapsed by default so the
    /// header stays compact and the video list isn't pushed below the fold.
    @State private var isDetailsExpanded = false
    @State private var showsNavigationTitle = false
    @State private var searchText = ""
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

    /// The artwork, and the skeleton that stands in for it, run beneath the transparent bar.
    private var usesImmersiveHeader: Bool {
        !isSearching && (model.details != nil || model.isLoading)
    }

    private var displaysWatchProgress: Bool {
        showHistoryProgressBars && !(incognitoEnabled && incognitoHideWatchProgress)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if let details = model.details {
                    if !isSearching {
                        VStack(alignment: .leading, spacing: 0) {
                            artworkHeader(details)
                            VStack(alignment: .leading, spacing: 14) {
                                if let description = details.playlist.descriptionText, !description.isEmpty {
                                    PlaylistDescriptionBlock(
                                        descriptionText: description,
                                        isExpanded: $isDetailsExpanded
                                    )
                                }
                                actionToolbar(details)
                            }
                            .padding(.top, 12)
                            .padding(.bottom, 14)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }

                    videosList(details)
                        .padding(.top, isSearching ? 16 : 0)
                        .padding(.bottom, 16)
                } else if model.isLoading {
                    playlistPlaceholder
                } else if model.errorState != nil {
                    ContentUnavailableView {
                        Label("Unable to Load Playlist", systemImage: "wifi.exclamationmark")
                    } actions: {
                        Button("Try Again") { Task { await model.load() } }
                            .buttonStyle(.bordered)
                    }
                    .frame(maxWidth: .infinity)
                    .containerRelativeFrame(.vertical)
                }
            }
        }
        .ignoresSafeArea(.container, edges: usesImmersiveHeader ? .top : [])
        .background(MediaStyle.pageBackground)
        .coordinateSpace(name: "playlistScroll")
        .onPreferenceChange(PlaylistTitlePositionKey.self) { titleBottom in
            guard titleBottom.isFinite else { return }
            showsNavigationTitle = model.details != nil && titleBottom <= 0
        }
        .navigationTitle(isSearching || showsNavigationTitle ? (model.details?.playlist.title ?? "") : "")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $searchText, prompt: "Search playlist")
        .minimizedSearchField()
        .toolbarBackground(isSearching || showsNavigationTitle ? .visible : .hidden, for: .navigationBar)
        .toolbarColorScheme(isSearching || showsNavigationTitle ? nil : .dark, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                if let details = model.details {
                    moreMenu(details)
                }
            }
        }
        .task { await model.load() }
        .task(id: "\(model.details?.playlist.id ?? ""):\(searchQuery)") {
            let query = searchQuery
            guard !query.isEmpty, model.details != nil else { return }
            do { try await Task.sleep(for: .milliseconds(400)) }
            catch { return }
            await model.loadRemainingPagesForSearch(for: query)
        }
        .task(id: model.details?.playlist.id) {
            guard let id = model.details?.playlist.id else { return }
            isSavedLocally = await localPlaylistService.isRemoteSaved(id: id)
        }
        .task(id: "\(showHistoryProgressBars):\(incognitoEnabled):\(incognitoHideWatchProgress):" + (model.details?.videos.map(\.id).joined(separator: ",") ?? "")) {
            let ids = model.details?.videos.map(\.id) ?? []
            let summary = displaysWatchProgress
                ? await PersistenceWriter.shared.watchHistorySummary(videoIDs: ids)
                : WatchHistorySummary()
            playbackProgress = summary.progress
            watchStatuses = summary.statuses
        }
        .errorToast(Bindable(model).errorState)
    }

    /// Reserves the loaded artwork, action row, metadata, and first video rows. Only opacity
    private var playlistPlaceholder: some View {
        VStack(alignment: .leading, spacing: 16) {
            Rectangle()
                .fill(MediaStyle.placeholderFill)
                .aspectRatio(PlaylistArtworkHeader.aspectRatio, contentMode: .fit)
                .overlay(alignment: .bottomLeading) {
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
                    .padding(.bottom, 14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }

            HStack(spacing: 8) {
                ForEach([CGFloat(100), 96], id: \.self) { width in
                    Capsule()
                        .fill(.quaternary)
                        .frame(width: width, height: 34)
                }
                Spacer(minLength: 8)
                Circle()
                    .fill(.quaternary)
                    .frame(width: 34, height: 34)
            }
            .padding(.horizontal, 16)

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
        .modifier(SkeletonPulse())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Loading playlist")
        .allowsHitTesting(false)
    }

    // MARK: - Artwork

    @ViewBuilder
    private func artworkHeader(_ details: PlaylistDetails) -> some View {
        PlaylistArtworkHeader(details: details)
    }

    // MARK: - Actions

    private func actionToolbar(_ details: PlaylistDetails) -> some View {
        let playable = details.videos.contains { !blocklist.blocks($0) }
        return HStack(spacing: 18) {
            PlaylistHeaderActionButton(title: "Play all", systemImage: "play.fill", style: .primary) {
                if let first = details.videos.first(where: { !blocklist.blocks($0) }) {
                    player.loadPlaylist(details, startAt: first)
                }
            }
            .disabled(!playable)
            PlaylistHeaderActionButton(title: "Shuffle", systemImage: "shuffle") {
                if let first = details.videos.filter({ !blocklist.blocks($0) }).randomElement() {
                    player.loadPlaylist(details, startAt: first, shuffled: true)
                }
            }
            .disabled(!playable)
            Spacer(minLength: 8)
            downloadButton(details)
        }
        .padding(.horizontal)
    }

    private func downloadButton(_ details: PlaylistDetails) -> some View {
        let job = playlistDownloads.manifest(for: details.playlist.id)
        let isActive = job.map { [.queued, .preparing, .downloading].contains($0.status) } ?? false
        let isComplete = job.map { $0.status == .finished && isFullyDownloaded($0) } ?? false

        return PlaylistHeaderIconButton(
            systemImage: isActive ? "stop.fill" : (isComplete ? "checkmark" : "arrow.down"),
            accessibilityLabel: downloadActionTitle(for: details.playlist.id),
            progress: isActive ? downloadProgress(job) : nil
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

    @ViewBuilder
    private func moreMenu(_ details: PlaylistDetails) -> some View {
        Menu {
            if let url = details.playlist.youtubeURL {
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
            Button {
                Task { await toggleLocalSave(details.playlist) }
            } label: {
                if isSavingLocally {
                    Label("Saving…", systemImage: "arrow.down.circle")
                } else if isSavedLocally {
                    Label("Remove saved playlist", systemImage: "bookmark.fill")
                } else {
                    Label("Save playlist", systemImage: "bookmark")
                }
            }
            .disabled(isSavingLocally)
        } label: {
            Image(systemName: "ellipsis")
                .font(.body.weight(.semibold))
                .foregroundStyle(isSearching || showsNavigationTitle ? Color.primary : Color.white)
        }
        .accessibilityLabel("More playlist actions")
    }

    // MARK: - Videos

    @ViewBuilder
    private func videosList(_ details: PlaylistDetails) -> some View {
        let query = searchQuery
        let videos = (isSearching
            ? details.videos.filter {
                $0.title.localizedStandardContains(query) || $0.channelName.localizedStandardContains(query)
            }
            : details.videos).filter { !blocklist.blocks($0) }
        if details.videos.isEmpty && !model.isLoadingMore && !model.canLoadMore && !isSearching {
            ContentUnavailableView(
                "No Videos",
                systemImage: "rectangle.stack"
            )
            .padding(.vertical, 24)
        } else {
            LazyVStack(spacing: 0) {
                if isSearching && videos.isEmpty {
                    if model.isSearchingPages || model.isLoadingMore
                        || (model.canLoadMore && !model.paginationFailed) {
                        ProgressView("Searching playlist…")
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 32)
                    } else if model.paginationFailed {
                        ContentUnavailableView(
                            "Search paused",
                            systemImage: "wifi.exclamationmark"
                        )
                        .padding(.vertical, 24)
                    } else {
                        ContentUnavailableView.search(text: query)
                            .padding(.vertical, 24)
                    }
                }
                ForEach(Array(videos.enumerated()), id: \.element.id) { index, video in
                    VideoRow(
                        video: video,
                        accessory: .actions(offersPlayNext: true),
                        playbackProgress: displaysWatchProgress ? playbackProgress[video.id] : nil,
                        watchStatus: displaysWatchProgress ? watchStatuses[video.id] : nil,
                        onTap: {
                            // Make sure the queue reflects the playlist's order before kicking off
                            // playback, so "next video" actually means the next playlist entry.
                            player.loadPlaylist(details, startAt: video)
                        }
                    )
                    .padding(.leading, MediaStyle.listRowInsets.leading)
                    .padding(.trailing, MediaStyle.listRowInsets.trailing)
                    .padding(.vertical, MediaStyle.listRowInsets.top)
                    .onAppear {
                        // Trigger the next-page fetch when the row 5 from the bottom appears.
                        // PlaylistService caches the continuation token on the response struct, so
                        // each `loadMore` advances the cursor for subsequent calls.
                        if !isSearching, index >= videos.count - 5,
                           model.canLoadMore, !model.paginationFailed {
                            Task { await model.loadMore() }
                        }
                    }
                }
                if isSearching && model.isSearchingPages && !videos.isEmpty {
                    ProgressView("Searching remaining videos…")
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 16)
                }
                if (model.canLoadMore || model.isLoadingMore) && !model.isSearchingPages {
                    if isSearching {
                        Text("More playlist videos may contain matches.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity)
                            .padding(.horizontal, 20)
                            .padding(.top, 12)
                    }
                    MediaPaginationFooter(isLoading: model.isLoadingMore, isRetry: model.paginationFailed) {
                        Task {
                            if isSearching && model.paginationFailed {
                                await model.loadRemainingPagesForSearch(for: query)
                            } else {
                                await model.loadMore()
                            }
                        }
                    }
                    .onAppear {
                        if !isSearching, model.canLoadMore, !model.paginationFailed {
                            Task { await model.loadMore() }
                        }
                    }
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

    private func toggleLocalSave(_ playlist: Playlist) async {
        if isSavedLocally {
            await localPlaylistService.removeRemotePlaylist(id: playlist.id)
            isSavedLocally = false
        } else {
            isSavingLocally = true
            defer { isSavingLocally = false }
            do {
                try await localPlaylistService.saveRemotePlaylist(playlist)
                isSavedLocally = true
            } catch { return }
        }
    }

}
