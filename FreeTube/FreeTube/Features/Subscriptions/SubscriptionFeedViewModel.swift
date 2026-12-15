import Foundation
import Observation

@available(iOS 17.0, *)
@Observable
@MainActor
final class SubscriptionFeedViewModel {
    private(set) var videos: [Video] = []
    private(set) var playbackProgress: [String: Double] = [:]
    private(set) var watchStatuses: [String: WatchHistoryStatus] = [:]
    private(set) var isRefreshing = false
    private(set) var showsRefreshProgress = false
    private(set) var isLoadingMore = false
    private(set) var refreshedChannels = 0
    private(set) var refreshChannelCount = 0
    private(set) var hasLoaded = false
    private(set) var firstPageRevision = 0
    private(set) var failedChannels: [LocalSubscription] = []
    private(set) var isRefreshWarningDismissed = false
    private(set) var canLoadMore = false
    private(set) var lastRefreshAt: Date?
    private(set) var lastRefreshAttemptAt: Date?
    private(set) var lastCompleteRefreshAt: Date?
    struct RemovedItem: Identifiable {
        let id = UUID()
        let videoID: String
        let snapshot: SubscriptionFeedSnapshot?
    }

    private(set) var selectedGroupID: UUID?
    private(set) var removedItem: RemovedItem?
    private(set) var hiddenSuggestedIDs: Set<String> = []
    @ObservationIgnored private var removedDismissTask: Task<Void, Never>?

    private let pageSize = 100
    private var visibleLimit = 100
    private var cacheGeneration = 0
    private var cachedSnapshots: [SubscriptionFeedSnapshot] = []
    @ObservationIgnored private var activeRefreshTask: Task<SubscriptionFeedRefresh, Never>?
    @ObservationIgnored private var activeRefreshID: UUID?
    @ObservationIgnored private var activeViewCountTask: Task<[String: Int], Never>?
    @ObservationIgnored private var activeViewCountID: UUID?

    private let service: any SubscriptionFeedServicing
    private let writer: PersistenceWriter
    private let subscriptions: LocalSubscriptionStore
    private let groups: LocalSubscriptionGroupStore
    private let defaults: UserDefaults
    private let log = AppLog(subsystem: "com.leshko.freetube", category: "SubscriptionFeed")
    private static let lastCompleteRefreshKey = "com.leshko.freetube.lastCompleteSubscriptionFeedRefresh"
    private static let lastCompleteSubscriptionKey = "com.leshko.freetube.lastCompleteSubscriptionIDs"
    private static let lastViewCountBatchKey = "com.leshko.freetube.lastFeedViewCountBatch"
    private static let nextViewCountChannelKey = "com.leshko.freetube.nextFeedViewCountChannel"
    private var completedSubscriptionIDs: String?

    init(
        service: any SubscriptionFeedServicing = SubscriptionFeedService(),
        writer: PersistenceWriter = .shared,
        subscriptions: LocalSubscriptionStore = .shared,
        groups: LocalSubscriptionGroupStore = .shared,
        defaults: UserDefaults = .standard
    ) {
        self.service = service
        self.writer = writer
        self.subscriptions = subscriptions
        self.groups = groups
        self.defaults = defaults
        self.completedSubscriptionIDs = defaults.string(forKey: Self.lastCompleteSubscriptionKey)
        let storedCompletion = defaults.double(forKey: Self.lastCompleteRefreshKey)
        self.lastCompleteRefreshAt = storedCompletion > 0
            ? Date(timeIntervalSince1970: storedCompletion) : nil
    }

    var hasSubscriptions: Bool { !subscriptions.subscriptions.isEmpty }
    var lastCompleteRefreshForCurrentSubscriptions: Date? {
        completedSubscriptionIDs == subscriptionIDs ? lastCompleteRefreshAt : nil
    }
    var failedChannelCount: Int { failedChannels.count }

    private var subscriptionIDs: String {
        subscriptions.subscriptions.map(\.id).sorted().joined(separator: ",")
    }
    var selectedGroupName: String? {
        guard let selectedGroupID else { return nil }
        return groups.groups.first(where: { $0.id == selectedGroupID })?.name
    }

    func selectGroup(_ id: UUID?) async {
        selectedGroupID = id
        visibleLimit = pageSize
        await loadCache()
    }

    func groupsChanged() async {
        if let selectedGroupID, !groups.groups.contains(where: { $0.id == selectedGroupID }) {
            self.selectedGroupID = nil
        }
        await loadCache()
    }

    var didLastRefreshCompletelyFail: Bool {
        hasLoaded
            && !isRefreshing
            && refreshChannelCount > 0
            && failedChannelCount >= refreshChannelCount
    }

    func load() async {
        await loadCache()
        hasLoaded = true
        if !Task.isCancelled, videos.isEmpty, hasSubscriptions { await refresh() }
    }

    func refreshProgress() async {
        let generation = cacheGeneration
        let summary = await writer.watchHistorySummary(videoIDs: videos.map(\.id))
        guard generation == cacheGeneration else { return }
        playbackProgress = summary.progress
        watchStatuses = summary.statuses
    }

    func reloadCachedFeed() async {
        guard !isRefreshing else { return }
        await loadCache()
    }

    func refresh(resetPagination: Bool = true) async {
        guard !isRefreshing else { return }
        activeViewCountTask?.cancel()
        activeViewCountTask = nil
        activeViewCountID = nil
        let priorVisibleIDs = Set(videos.map(\.id))
        let refreshID = UUID()
        activeRefreshID = refreshID
        isRefreshing = true
        showsRefreshProgress = true
        lastRefreshAttemptAt = .now
        failedChannels = []
        isRefreshWarningDismissed = false
        refreshedChannels = 0
        let snapshot = subscriptions.subscriptions
        refreshChannelCount = snapshot.count
        let task = Task { [service, writer] in
            await writer.pruneSubscriptionFeed(validChannelIDs: Set(snapshot.map(\.id)))
            return await service.refresh(subscriptions: snapshot) { [weak self] completed, total in
                await self?.updateRefreshProgress(completed: completed, total: total, for: refreshID)
            }
        }
        activeRefreshTask = task
        let result = await task.value
        guard activeRefreshID == refreshID else {
            if activeRefreshID == nil { await loadCache() }
            return
        }
        activeRefreshTask = nil
        activeRefreshID = nil
        if task.isCancelled {
            log.info("Feed refresh cancelled after \(refreshedChannels, privacy: .public)/\(snapshot.count, privacy: .public) channels")
            isRefreshing = false
            showsRefreshProgress = false
            refreshedChannels = 0
            refreshChannelCount = 0
            await loadCache()
            return
        }
        failedChannels = result.failedChannels
        if result.succeeded > 0 {
            defaults.set(Date.now.timeIntervalSince1970, forKey: Self.lastViewCountBatchKey)
        }
        if result.succeeded == snapshot.count, result.failedChannels.isEmpty {
            let completedAt = Date.now
            lastCompleteRefreshAt = completedAt
            completedSubscriptionIDs = subscriptionIDs
            defaults.set(completedAt.timeIntervalSince1970, forKey: Self.lastCompleteRefreshKey)
            defaults.set(completedSubscriptionIDs, forKey: Self.lastCompleteSubscriptionKey)
        }
        if resetPagination { visibleLimit = pageSize }
        await loadCache()
        isRefreshing = false
        showsRefreshProgress = false
        let newVisibleCount = Set(videos.map(\.id)).subtracting(priorVisibleIDs).count
        log.info("Feed refresh completed: channels=\(result.succeeded, privacy: .public)/\(snapshot.count, privacy: .public), failed=\(result.failedChannels.count, privacy: .public), visible=\(videos.count, privacy: .public), newly visible IDs=\(newVisibleCount, privacy: .public)")
    }

    func refreshViewCountBatchIfDue(interval: FeedRefreshInterval) async {
        guard hasLoaded, !isRefreshing, activeViewCountTask == nil else { return }
        let lastAttempt = defaults.double(forKey: Self.lastViewCountBatchKey)
        guard lastAttempt == 0 || Date.now.timeIntervalSince1970 - lastAttempt >= interval.seconds else { return }
        let channelIDs = subscriptions.subscriptions.map(\.id).sorted()
        guard !channelIDs.isEmpty else { return }
        let start = defaults.integer(forKey: Self.nextViewCountChannelKey) % channelIDs.count
        let batch = (0..<min(4, channelIDs.count)).map { channelIDs[(start + $0) % channelIDs.count] }
        let batchID = UUID()
        activeViewCountID = batchID
        defaults.set(Date.now.timeIntervalSince1970, forKey: Self.lastViewCountBatchKey)
        defaults.set((start + batch.count) % channelIDs.count, forKey: Self.nextViewCountChannelKey)
        let task = Task { [service] in await service.refreshViewCounts(channelIDs: batch) }
        activeViewCountTask = task
        let changes = await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
        guard activeViewCountID == batchID else { return }
        activeViewCountID = nil
        activeViewCountTask = nil
        guard !Task.isCancelled, !changes.isEmpty else { return }
        cachedSnapshots = cachedSnapshots.map { snapshot in
            guard let count = changes[snapshot.video.id] else { return snapshot }
            return SubscriptionFeedSnapshot(
                video: snapshot.video.withViewCount(count),
                sortDate: snapshot.sortDate,
                refreshedAt: snapshot.refreshedAt
            )
        }
        videos = videos.map { video in
            guard let count = changes[video.id] else { return video }
            return video.withViewCount(count)
        }
        log.info("Updated cached view counts for \(changes.count, privacy: .public) feed videos")
    }

    func retryFailedChannels() async {
        let channels = failedChannels
        guard !channels.isEmpty, !isRefreshing else { return }
        activeViewCountTask?.cancel()
        activeViewCountTask = nil
        activeViewCountID = nil
        let refreshID = UUID()
        activeRefreshID = refreshID
        isRefreshing = true
        showsRefreshProgress = true
        refreshedChannels = 0
        refreshChannelCount = channels.count
        let task = Task { [service] in
            await service.refresh(subscriptions: channels) { [weak self] completed, total in
                await self?.updateRefreshProgress(completed: completed, total: total, for: refreshID)
            }
        }
        activeRefreshTask = task
        let result = await task.value
        guard activeRefreshID == refreshID else {
            if activeRefreshID == nil { await loadCache() }
            return
        }
        activeRefreshTask = nil
        activeRefreshID = nil
        guard !task.isCancelled else {
            log.info("Feed retry cancelled")
            isRefreshing = false
            showsRefreshProgress = false
            refreshedChannels = 0
            refreshChannelCount = 0
            await loadCache()
            return
        }
        failedChannels = result.failedChannels
        isRefreshWarningDismissed = result.failedChannels.isEmpty
        await loadCache()
        isRefreshing = false
        showsRefreshProgress = false
        log.info("Feed retry completed: channels=\(result.succeeded, privacy: .public)/\(channels.count, privacy: .public), failed=\(result.failedChannels.count, privacy: .public)")
    }

    func cancelRefresh() {
        guard isRefreshing else { return }
        activeRefreshID = nil
        activeRefreshTask?.cancel()
        activeRefreshTask = nil
        isRefreshing = false
        showsRefreshProgress = false
        refreshedChannels = 0
        refreshChannelCount = 0
    }

    func dismissRefreshWarning() {
        isRefreshWarningDismissed = true
    }

    private func updateRefreshProgress(completed: Int, total: Int, for refreshID: UUID) {
        guard activeRefreshID == refreshID else { return }
        refreshedChannels = completed
        refreshChannelCount = total
    }

    func loadMore() async {
        guard canLoadMore, !isLoadingMore, !isRefreshing else { return }
        isLoadingMore = true
        defer { isLoadingMore = false }
        visibleLimit += pageSize
        await loadCache()
    }

    /// Removes a cached feed entry until its channel refreshes again. Suggested rows are hidden
    /// for this session only, since they are not stored.
    func remove(_ video: Video) async {
        if let snapshot = cachedSnapshots.first(where: { $0.video.id == video.id }) {
            showRemovalNotice(RemovedItem(videoID: video.id, snapshot: snapshot))
            await writer.removeSubscriptionFeedVideo(videoID: video.id)
            await loadCache()
        } else {
            hiddenSuggestedIDs.insert(video.id)
            showRemovalNotice(RemovedItem(videoID: video.id, snapshot: nil))
        }
    }

    func undoRemoval() async {
        guard let removedItem else { return }
        removedDismissTask?.cancel()
        self.removedItem = nil
        if let snapshot = removedItem.snapshot {
            await writer.restoreSubscriptionFeedVideo(snapshot)
            await loadCache()
        } else {
            hiddenSuggestedIDs.remove(removedItem.videoID)
        }
    }

    private func showRemovalNotice(_ removal: RemovedItem) {
        removedItem = removal
        removedDismissTask?.cancel()
        removedDismissTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled, self?.removedItem?.id == removal.id else { return }
            self?.removedItem = nil
        }
    }

    func refreshOrdering() {
        guard !cachedSnapshots.isEmpty else { return }
        videos = orderedVideos(from: cachedSnapshots)
    }

    private func orderedVideos(from snapshots: [SubscriptionFeedSnapshot]) -> [Video] {
        let preferences = UserPreferences()
        let configuration = SubscriptionFeedOrdering.Configuration(
            isEnabled: preferences.spaceSubscriptionFeedVideos,
            channelGap: preferences.feedChannelSpacing,
            groupGap: preferences.feedGroupSpacing,
            maximumDateShift: TimeInterval(preferences.feedSpacingMaximumShiftHours) * 60 * 60,
            groups: groups.groups,
            selectedGroupID: selectedGroupID
        )
        let savedAvatars = subscriptions.subscriptions.reduce(into: [String: URL]()) { urls, subscription in
            if let url = subscription.thumbnailURL { urls[subscription.id] = url }
        }
        return SubscriptionFeedOrdering.diversified(
            snapshots, pageSize: pageSize, configuration: configuration
        ).map { snapshot in
            let video = snapshot.video
            guard video.channelThumbnailURL == nil,
                  let savedAvatar = savedAvatars[video.channelID] else { return video }
            return video.withChannelThumbnailURL(savedAvatar)
        }
    }

    private func loadCache() async {
        cacheGeneration += 1
        let generation = cacheGeneration
        let isFirstPage = visibleLimit == pageSize
        let channelIDs = selectedGroupID.flatMap { id in
            groups.groups.first(where: { $0.id == id })?.channelIDs
        }
        let snapshots = await writer.fetchSubscriptionFeed(limit: visibleLimit, channelIDs: channelIDs)
        let refreshedVideos = orderedVideos(from: snapshots)
        let totalCount = await writer.subscriptionFeedCount(channelIDs: channelIDs)
        let watchSummary = await writer.watchHistorySummary(videoIDs: refreshedVideos.map(\.id))
        let refreshDate = await writer.latestSubscriptionFeedRefreshDate()
        guard generation == cacheGeneration else { return }
        cachedSnapshots = snapshots
        videos = refreshedVideos
        canLoadMore = refreshedVideos.count < totalCount
        playbackProgress = watchSummary.progress
        watchStatuses = watchSummary.statuses
        lastRefreshAt = refreshDate
        if isFirstPage { firstPageRevision &+= 1 }
    }
}
