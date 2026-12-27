import Foundation
import Observation

@available(iOS 17.0, *)
@Observable
@MainActor
final class ChannelViewModel {
    /// Which content tab a paginated request targets; video sort is tracked separately.
    enum Tab: String, CaseIterable, Identifiable {
        case allVideos, shorts, directs, playlists
        var id: String { rawValue }
    }

    let channelID: String
    private(set) var details: ChannelDetails?
    /// Join label such as "Joined Mar 21, 2008", from the about-panel continuation.
    private(set) var joinedText: String?
    // Reserve loading geometry from the first frame; `.task` starts later.
    private(set) var isLoading: Bool = true
    private(set) var isRefreshing = false
    private(set) var initialLoadFailed = false
    /// True while a per-tab continuation request is in flight.
    private(set) var isLoadingMore: [Tab: Bool] = [:]
    private(set) var videoTabs: [ChannelVideoSort: ChannelTab<Video>] = [:]
    private(set) var loadingVideoSorts: Set<ChannelVideoSort> = []
    private(set) var loadingMoreVideoSorts: Set<ChannelVideoSort> = []
    private(set) var videoSearchQuery = ""
    private(set) var videoSearchResults: [Video] = []
    private(set) var videoSearchContinuation: String?
    private(set) var isSearchingVideos = false
    private(set) var isLoadingMoreVideoSearch = false
    private(set) var videoSearchFailed = false
    private(set) var videoSearchPaginationFailed = false
    var errorState: ErrorState?

    private let service: any ChannelServicing
    private let searchService: any ChannelSearchServicing
    private let localSubscriptions: LocalSubscriptionStore
    private let writer: PersistenceWriter
    private let cache: ChannelDetailsCache
    // Observed so pagination availability updates when background revalidation finishes.
    private var initialLoadTask: Task<Void, Never>?
    private var videoSearchGeneration = 0

    init(
        channelID: String,
        service: any ChannelServicing = ChannelService(),
        localSubscriptions: LocalSubscriptionStore = .shared,
        writer: PersistenceWriter = .shared,
        cache: ChannelDetailsCache = .shared,
        searchService: any ChannelSearchServicing = SearchService()
    ) {
        self.channelID = channelID
        self.service = service
        self.localSubscriptions = localSubscriptions
        self.writer = writer
        self.cache = cache
        self.searchService = searchService
    }

    func load() async {
        if let task = initialLoadTask {
            // Reopening joins the request the cancelled view's task already owns.
            await task.value
            return
        }
        initialLoadFailed = false
        errorState = nil
        isLoading = true
        let task = Task { [weak self] in
            guard let self else { return }
            await self.performInitialLoad()
        }
        initialLoadTask = task
        await task.value
    }

    /// Keeps the current page visible until a complete replacement is ready.
    func refresh(activeSort: ChannelVideoSort = .newest) async {
        guard details != nil else {
            await load()
            return
        }
        guard !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }
        await load()
        guard errorState == nil, let refreshed = details else { return }
        let previousSort = activeSort == .newest ? nil : videoTabs[activeSort]
        videoTabs = [.newest: refreshed.videos]
        if let previousSort { videoTabs[activeSort] = previousSort }
        if activeSort != .newest {
            do {
                let remote = try await service.fetchVideos(channelID: channelID, sort: activeSort)
                if !remote.items.isEmpty { videoTabs[activeSort] = enrichingChannelMetadata(in: remote) }
            } catch {
                // The existing sorted page remains usable if this optional request fails.
                errorState = ErrorState(from: error)
            }
        }
        // An empty Videos tab can be a parser miss; keep the cached feed.
        if !refreshed.videos.items.isEmpty,
           localSubscriptions.subscriptions.contains(where: { $0.id == channelID }) {
            await writer.replaceSubscriptionFeedChannel(
                channelID: channelID, videos: refreshed.videos.items, refreshedAt: .now
            )
            NotificationCenter.default.post(name: .subscriptionFeedChannelDidRefresh, object: nil)
        }
    }

    private func performInitialLoad() async {
        defer {
            isLoading = false
            initialLoadTask = nil
        }
        if details == nil, let cached = cache.details(for: channelID) {
            // Show the cached page now; the request below revalidates it.
            let subscribed = localSubscriptions.subscriptions.contains { $0.id == channelID }
            details = cached.replacingChannel(cached.channel.withSubscribed(subscribed))
            videoTabs[.newest] = details?.videos
            isLoading = false
            Task { [weak self] in await self?.hydrateJoinedDateIfNeeded() }
        }
        do {
            var loadedDetails = try await service.fetchChannel(id: channelID)
            if loadedDetails.channel.thumbnailURL == nil,
               let savedAvatar = localSubscriptions.subscriptions.first(where: { $0.id == channelID })?.thumbnailURL {
                loadedDetails = loadedDetails.replacingChannel(
                    loadedDetails.channel.withThumbnailURL(savedAvatar)
                )
            }
            details = loadedDetails
            videoTabs[.newest] = loadedDetails.videos
            cache.store(loadedDetails, for: channelID)
            if let channel = details?.channel, channel.isSubscribed {
                // An imported CSV has no artwork; refresh its stored metadata.
                localSubscriptions.add(channel)
            }
            if loadedDetails.channel.thumbnailURL == nil {
                Task { [weak self] in await self?.hydrateAvatarIfNeeded() }
            }
            Task { [weak self] in await self?.hydrateJoinedDateIfNeeded() }
        } catch {
            guard !Task.isCancelled, !(error is CancellationError) else { return }
            initialLoadFailed = details == nil
            errorState = ErrorState(from: error)
        }
    }

    private func hydrateJoinedDateIfNeeded() async {
        if let existing = joinedText, !existing.isEmpty { return }
        if let cached = ChannelPreviewMetadataStore.shared.pageInfo(for: channelID).joinedText,
           !cached.isEmpty {
            joinedText = cached
            return
        }
        guard let fetched = await ChannelJoinedDateFetcher.fetch(channelID: channelID),
              !fetched.isEmpty else { return }
        joinedText = fetched
        ChannelPreviewMetadataStore.shared.adoptJoinedText(fetched, for: channelID)
    }

    /// Cached pages cannot paginate until revalidation finishes.
    private var isRevalidating: Bool {
        initialLoadTask != nil
    }

    private func hydrateAvatarIfNeeded() async {
        guard details?.channel.thumbnailURL == nil,
              let avatar = await service.fetchChannelAvatar(id: channelID),
              let current = details,
              current.channel.thumbnailURL == nil else { return }
        let updatedChannel = current.channel.withThumbnailURL(avatar)
        details = current.replacingChannel(updatedChannel)
        if updatedChannel.isSubscribed { localSubscriptions.add(updatedChannel) }
    }

    /// Subscription is deliberately device-only. No YouTube account mutation is performed.
    func toggleSubscribe() async {
        guard let current = details else { return }
        let wasSubscribed = current.channel.isSubscribed
        if wasSubscribed {
            localSubscriptions.remove(channelID: current.channel.id)
        } else {
            localSubscriptions.add(current.channel)
        }
        // Optimistic flip — rebuild `details` without another channel request.
        let c = current.channel
        let updatedChannel = Channel(
            id: c.id,
            name: c.name,
            handle: c.handle,
            thumbnailURL: c.thumbnailURL,
            bannerURL: c.bannerURL,
            subscriberCount: c.subscriberCount,
            videoCount: c.videoCount,
            isSubscribed: !wasSubscribed,
            descriptionText: c.descriptionText
        )
        details = current.replacingChannel(updatedChannel)
    }

    /// True when YouTubeKit still has a continuation token for the underlying content tab.
    func canLoadMore(for tab: Tab) -> Bool {
        guard let details, !isRevalidating else { return false }
        if isLoadingMore[tab] == true { return false }
        switch tab {
        case .allVideos:
            return details.videos.continuationToken != nil
        case .shorts:
            return details.shorts.continuationToken != nil
        case .directs:
            return details.directs.continuationToken != nil
        case .playlists:
            return details.playlists.continuationToken != nil
        }
    }

    /// Appends the next page onto `details`; `@Observable` re-renders the views.
    func loadMore(for tab: Tab) async {
        guard canLoadMore(for: tab), let current = details else { return }
        isLoadingMore[tab] = true
        defer { isLoadingMore[tab] = false }
        do {
            switch tab {
            case .allVideos:
                let next = try await service.fetchVideosNextPage(channelID: channelID)
                details = current.appendingVideos(next)
                videoTabs[.newest] = details?.videos
            case .shorts:
                let next = try await service.fetchShortsNextPage(channelID: channelID)
                details = current.appendingShorts(next)
            case .directs:
                let next = try await service.fetchDirectsNextPage(channelID: channelID)
                details = current.appendingDirects(next)
            case .playlists:
                let next = try await service.fetchPlaylistsNextPage(channelID: channelID)
                details = current.appendingPlaylists(next)
            }
        } catch {
            errorState = ErrorState(from: error)
        }
    }

    func videos(for sort: ChannelVideoSort) -> [Video] {
        if let tab = videoTabs[sort] { return tab.items }
        return sort == .newest ? (details?.videos.items ?? []) : []
    }

    func hasLoadedVideos(for sort: ChannelVideoSort) -> Bool {
        sort == .newest ? details != nil : videoTabs[sort] != nil
    }

    func isLoadingVideos(for sort: ChannelVideoSort) -> Bool {
        loadingVideoSorts.contains(sort)
    }

    func loadVideos(sort: ChannelVideoSort) async {
        guard videoTabs[sort] == nil, !loadingVideoSorts.contains(sort) else { return }
        loadingVideoSorts.insert(sort)
        defer { loadingVideoSorts.remove(sort) }
        do {
            let remote = try await service.fetchVideos(channelID: channelID, sort: sort)
            if remote.items.isEmpty, !(details?.videos.items.isEmpty ?? true) {
                throw YouTubeServiceError.decoding(NSError(
                    domain: "ChannelViewModel",
                    code: -5,
                    userInfo: [NSLocalizedDescriptionKey: "YouTube returned an empty sorted Videos tab."]
                ))
            }
            videoTabs[sort] = enrichingChannelMetadata(in: remote)
        } catch {
            // Sort the loaded page locally; it is not a complete server-sorted result.
            videoTabs[sort] = ChannelTab(
                items: sort.localFallback(details?.videos.items ?? []),
                continuationToken: nil
            )
            errorState = ErrorState(from: error)
        }
    }

    func canLoadMoreVideos(sort: ChannelVideoSort) -> Bool {
        videoTabs[sort]?.continuationToken != nil && !loadingMoreVideoSorts.contains(sort)
    }

    var canLoadMoreVideoSearch: Bool {
        videoSearchContinuation != nil && !isLoadingMoreVideoSearch
    }

    func searchVideos(query: String) async {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            clearVideoSearch()
            return
        }
        videoSearchGeneration &+= 1
        let generation = videoSearchGeneration
        videoSearchQuery = trimmed
        videoSearchResults = []
        videoSearchContinuation = nil
        videoSearchFailed = false
        videoSearchPaginationFailed = false
        isLoadingMoreVideoSearch = false
        isSearchingVideos = true
        defer {
            if videoSearchGeneration == generation { isSearchingVideos = false }
        }
        do {
            let result = try await searchService.searchChannel(channelID: channelID, query: trimmed)
            guard generation == videoSearchGeneration, !Task.isCancelled else { return }
            let page = enrichingChannelMetadata(in: ChannelTab(
                items: result.videos,
                continuationToken: result.continuationToken
            ))
            videoSearchResults = page.items
            videoSearchContinuation = page.continuationToken
        } catch {
            guard generation == videoSearchGeneration,
                  !Task.isCancelled,
                  !(error is CancellationError) else { return }
            videoSearchFailed = true
        }
    }

    func loadMoreVideoSearch() async {
        guard !isSearchingVideos,
              !isLoadingMoreVideoSearch,
              let token = videoSearchContinuation else { return }
        let generation = videoSearchGeneration
        videoSearchPaginationFailed = false
        isLoadingMoreVideoSearch = true
        defer {
            if videoSearchGeneration == generation { isLoadingMoreVideoSearch = false }
        }
        do {
            let result = try await searchService.fetchMoreChannelSearch(
                channelID: channelID,
                continuation: token
            )
            guard generation == videoSearchGeneration, !Task.isCancelled else { return }
            let page = enrichingChannelMetadata(in: ChannelTab(
                items: result.videos,
                continuationToken: result.continuationToken
            ))
            let known = Set(videoSearchResults.map(\.id))
            videoSearchResults.append(contentsOf: page.items.filter { !known.contains($0.id) })
            videoSearchContinuation = page.continuationToken
        } catch {
            guard generation == videoSearchGeneration,
                  !Task.isCancelled,
                  !(error is CancellationError) else { return }
            videoSearchPaginationFailed = true
        }
    }

    func clearVideoSearch() {
        videoSearchGeneration &+= 1
        videoSearchQuery = ""
        videoSearchResults = []
        videoSearchContinuation = nil
        isSearchingVideos = false
        isLoadingMoreVideoSearch = false
        videoSearchFailed = false
        videoSearchPaginationFailed = false
    }

    func loadMoreVideos(sort: ChannelVideoSort) async {
        guard canLoadMoreVideos(sort: sort), let current = videoTabs[sort] else { return }
        loadingMoreVideoSorts.insert(sort)
        defer { loadingMoreVideoSorts.remove(sort) }
        do {
            let page: ChannelTab<Video>
            if sort == .newest {
                page = try await service.fetchVideosNextPage(channelID: channelID)
                details = details?.appendingVideos(page)
            } else {
                page = try await service.fetchVideosNextPage(channelID: channelID, sort: sort)
            }
            let enrichedPage = enrichingChannelMetadata(in: page)
            videoTabs[sort] = ChannelTab(
                items: current.items + enrichedPage.items,
                continuationToken: enrichedPage.continuationToken
            )
        } catch {
            errorState = ErrorState(from: error)
        }
    }

    /// Row responses may omit owner metadata; reattach the loaded header identity.
    private func enrichingChannelMetadata(in tab: ChannelTab<Video>) -> ChannelTab<Video> {
        guard let channel = details?.channel else { return tab }
        return ChannelTab(
            items: tab.items.map { video in
                Video(
                    id: video.id,
                    title: video.title,
                    channelID: video.channelID.isEmpty ? channel.id : video.channelID,
                    channelName: video.channelName.isEmpty ? channel.name : video.channelName,
                    channelThumbnailURL: video.channelThumbnailURL ?? channel.thumbnailURL,
                    thumbnailURL: video.thumbnailURL,
                    duration: video.duration,
                    viewCount: video.viewCount,
                    publishedAt: video.publishedAt,
                    publishedRelative: video.publishedRelative,
                    descriptionSnippet: video.descriptionSnippet,
                    isLive: video.isLive,
                    isShort: video.isShort
                )
            },
            continuationToken: tab.continuationToken
        )
    }
}

private extension ChannelDetails {
    func replacingChannel(_ updated: Channel) -> ChannelDetails {
        ChannelDetails(
            channel: updated,
            videos: videos,
            shorts: shorts,
            directs: directs,
            playlists: playlists
        )
    }

    func appendingVideos(_ page: ChannelTab<Video>) -> ChannelDetails {
        ChannelDetails(
            channel: channel,
            videos: ChannelTab(items: videos.items + page.items, continuationToken: page.continuationToken),
            shorts: shorts,
            directs: directs,
            playlists: playlists
        )
    }
    func appendingShorts(_ page: ChannelTab<Video>) -> ChannelDetails {
        ChannelDetails(
            channel: channel,
            videos: videos,
            shorts: ChannelTab(items: shorts.items + page.items, continuationToken: page.continuationToken),
            directs: directs,
            playlists: playlists
        )
    }
    func appendingDirects(_ page: ChannelTab<Video>) -> ChannelDetails {
        ChannelDetails(
            channel: channel,
            videos: videos,
            shorts: shorts,
            directs: ChannelTab(items: directs.items + page.items, continuationToken: page.continuationToken),
            playlists: playlists
        )
    }
    func appendingPlaylists(_ page: ChannelTab<Playlist>) -> ChannelDetails {
        ChannelDetails(
            channel: channel,
            videos: videos,
            shorts: shorts,
            directs: directs,
            playlists: ChannelTab(items: playlists.items + page.items, continuationToken: page.continuationToken)
        )
    }
}
