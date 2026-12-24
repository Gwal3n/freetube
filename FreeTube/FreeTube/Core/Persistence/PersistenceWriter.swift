import Foundation
import SwiftData

/// Background `@ModelActor` for SwiftData writes (history, favorites, search, feed cache).
@available(iOS 17.0, *)
@ModelActor
actor PersistenceWriter {
    static let shared = PersistenceWriter(modelContainer: PersistenceController.sharedContainer)

    // MARK: - Subscription feed

    func fetchSubscriptionFeed(limit: Int, channelIDs: Set<String>? = nil) -> [SubscriptionFeedSnapshot] {
        if let channelIDs, channelIDs.isEmpty { return [] }
        let sort = [
            SortDescriptor(\SubscriptionFeedEntry.sortDate, order: .reverse),
            SortDescriptor(\SubscriptionFeedEntry.videoID)
        ]
        var descriptor: FetchDescriptor<SubscriptionFeedEntry>
        if let channelIDs {
            let ids = Array(channelIDs)
            descriptor = FetchDescriptor(
                predicate: #Predicate<SubscriptionFeedEntry> { ids.contains($0.channelID) },
                sortBy: sort
            )
        } else {
            descriptor = FetchDescriptor(sortBy: sort)
        }
        descriptor.fetchLimit = max(1, limit)
        return ((try? modelContext.fetch(descriptor)) ?? []).map { entry in
            SubscriptionFeedSnapshot(
                video: Video(
                    id: entry.videoID,
                    title: entry.title,
                    channelID: entry.channelID,
                    channelName: entry.channelName,
                    channelThumbnailURL: entry.channelThumbnailURL,
                    thumbnailURL: entry.thumbnailURL,
                    duration: entry.duration,
                    viewCount: entry.viewCount,
                    publishedAt: Self.estimatedPublishDate(entry.publishedRelative, relativeTo: entry.refreshedAt),
                    publishedRelative: entry.publishedRelative,
                    descriptionSnippet: nil,
                    isLive: entry.isLive,
                    isShort: false
                ),
                sortDate: entry.sortDate,
                refreshedAt: entry.refreshedAt
            )
        }
    }

    func subscriptionFeedCount(channelIDs: Set<String>? = nil) -> Int {
        if let channelIDs {
            guard !channelIDs.isEmpty else { return 0 }
            let ids = Array(channelIDs)
            return (try? modelContext.fetchCount(FetchDescriptor<SubscriptionFeedEntry>(
                predicate: #Predicate<SubscriptionFeedEntry> { ids.contains($0.channelID) }
            ))) ?? 0
        }
        return (try? modelContext.fetchCount(FetchDescriptor<SubscriptionFeedEntry>())) ?? 0
    }

    func latestSubscriptionFeedRefreshDate() -> Date? {
        var descriptor = FetchDescriptor<SubscriptionFeedEntry>(
            sortBy: [SortDescriptor(\SubscriptionFeedEntry.refreshedAt, order: .reverse)]
        )
        descriptor.fetchLimit = 1
        return (try? modelContext.fetch(descriptor))?.first?.refreshedAt
    }

    /// Replaces one channel; a failed refresh keeps its last rows.
    func replaceSubscriptionFeedChannel(channelID: String, videos: [Video], refreshedAt: Date) {
        let target = channelID
        let descriptor = FetchDescriptor<SubscriptionFeedEntry>(predicate: #Predicate { $0.channelID == target })
        for entry in (try? modelContext.fetch(descriptor)) ?? [] { modelContext.delete(entry) }
        for (index, video) in videos.enumerated() {
            modelContext.insert(SubscriptionFeedEntry(
                video: video,
                channelID: channelID,
                sortDate: Self.estimatedPublishDate(video.publishedRelative, relativeTo: refreshedAt)
                    ?? refreshedAt.addingTimeInterval(-Double(index)),
                refreshedAt: refreshedAt
            ))
        }
        try? modelContext.save()
    }

    /// Refreshes counts without changing feed order.
    func updateSubscriptionFeedViewCounts(channelID: String, videos: [Video]) -> [String: Int] {
        let target = channelID
        let descriptor = FetchDescriptor<SubscriptionFeedEntry>(predicate: #Predicate { $0.channelID == target })
        let counts = Dictionary(videos.compactMap { video -> (String, Int)? in
            guard let count = video.viewCount, count > 0 else { return nil }
            return (video.id, count)
        }, uniquingKeysWith: { _, newest in newest })
        var changed: [String: Int] = [:]
        for entry in (try? modelContext.fetch(descriptor)) ?? [] {
            guard let count = counts[entry.videoID], count != entry.viewCount else { continue }
            entry.viewCount = count
            changed[entry.videoID] = count
        }
        if !changed.isEmpty { try? modelContext.save() }
        return changed
    }

    /// Removes one video from the cached feed until its channel is refreshed again.
    func removeSubscriptionFeedVideo(videoID: String) {
        let target = videoID
        let descriptor = FetchDescriptor<SubscriptionFeedEntry>(predicate: #Predicate { $0.videoID == target })
        guard let entry = try? modelContext.fetch(descriptor).first else { return }
        modelContext.delete(entry)
        try? modelContext.save()
    }

    func restoreSubscriptionFeedVideo(_ snapshot: SubscriptionFeedSnapshot) {
        let target = snapshot.video.id
        let descriptor = FetchDescriptor<SubscriptionFeedEntry>(predicate: #Predicate { $0.videoID == target })
        for entry in (try? modelContext.fetch(descriptor)) ?? [] { modelContext.delete(entry) }
        modelContext.insert(SubscriptionFeedEntry(
            video: snapshot.video,
            channelID: snapshot.video.channelID,
            sortDate: snapshot.sortDate,
            refreshedAt: snapshot.refreshedAt
        ))
        try? modelContext.save()
    }

    func pruneSubscriptionFeed(validChannelIDs: Set<String>) {
        let descriptor = FetchDescriptor<SubscriptionFeedEntry>()
        for entry in (try? modelContext.fetch(descriptor)) ?? [] where !validChannelIDs.contains(entry.channelID) {
            modelContext.delete(entry)
        }
        try? modelContext.save()
    }

    private static func estimatedPublishDate(_ text: String?, relativeTo refreshedAt: Date) -> Date? {
        guard let text = text?.lowercased(),
              let numberRange = text.range(of: #"\d+"#, options: .regularExpression),
              let value = Double(text[numberRange]) else { return nil }
        let interval: TimeInterval
        if text.contains("second") { interval = value }
        else if text.contains("minute") { interval = value * 60 }
        else if text.contains("hour") { interval = value * 3_600 }
        else if text.contains("day") { interval = value * 86_400 }
        else if text.contains("week") { interval = value * 604_800 }
        else if text.contains("month") { interval = value * 2_629_746 }
        else if text.contains("year") { interval = value * 31_556_952 }
        else { return nil }
        return refreshedAt.addingTimeInterval(-interval)
    }

    // MARK: - WatchHistoryEntry

    func upsertWatchHistory(
        videoID: String,
        title: String,
        channelName: String,
        channelID: String,
        thumbnailURL: URL?,
        position: TimeInterval,
        duration: TimeInterval,
        saveProgress: Bool = true,
        playlistID: String? = nil,
        playlistTitle: String? = nil,
        playlistOrigin: PlaylistPlaybackOrigin? = nil
    ) {
        let target = videoID
        let descriptor = FetchDescriptor<WatchHistoryEntry>(predicate: #Predicate { $0.videoID == target })
        if let existing = try? modelContext.fetch(descriptor).first {
            existing.watchedAt = .now
            existing.title = title
            existing.channelName = channelName
            if !channelID.isEmpty { existing.channelID = channelID }
            existing.thumbnailURL = thumbnailURL
            if saveProgress { existing.lastPosition = position }
            // Don't erase progress before the new item reports a timeline.
            if saveProgress || duration > 0 { existing.duration = duration }
            existing.playlistID = playlistID
            existing.playlistTitle = playlistTitle
            existing.playlistOriginRaw = playlistOrigin?.rawValue
            existing.hiddenFromCarousel = false
        } else {
            modelContext.insert(WatchHistoryEntry(
                videoID: videoID,
                title: title,
                channelName: channelName,
                channelID: channelID.isEmpty ? nil : channelID,
                thumbnailURL: thumbnailURL,
                lastPosition: saveProgress ? position : 0,
                duration: duration,
                playlistID: playlistID,
                playlistTitle: playlistTitle,
                playlistOriginRaw: playlistOrigin?.rawValue
            ))
        }
        try? modelContext.save()
        NotificationCenter.default.post(name: .watchHistoryDidChange, object: nil)
    }

    /// Progress updates don't bump `watchedAt`.
    func updateWatchProgress(
        videoID: String,
        position: TimeInterval,
        duration: TimeInterval,
        notifyObservers: Bool = false
    ) {
        let target = videoID
        let descriptor = FetchDescriptor<WatchHistoryEntry>(predicate: #Predicate { $0.videoID == target })
        guard let existing = try? modelContext.fetch(descriptor).first else { return }
        existing.lastPosition = position
        existing.duration = duration
        try? modelContext.save()
        if notifyObservers {
            NotificationCenter.default.post(name: .watchHistoryDidChange, object: nil)
        }
    }

    func updateWatchHistoryMetadata(
        videoID: String,
        title: String,
        channelName: String,
        channelID: String,
        thumbnailURL: URL?
    ) {
        let target = videoID
        let descriptor = FetchDescriptor<WatchHistoryEntry>(predicate: #Predicate { $0.videoID == target })
        guard let existing = try? modelContext.fetch(descriptor).first else { return }
        existing.title = title
        existing.channelName = channelName
        if !channelID.isEmpty { existing.channelID = channelID }
        existing.thumbnailURL = thumbnailURL
        try? modelContext.save()
    }

    /// Only for an existing history row; never creates one.
    func updateWatchHistoryPlaylistContext(
        videoID: String,
        playlistID: String?,
        playlistTitle: String?,
        playlistOrigin: PlaylistPlaybackOrigin?,
        onlyIfCurrentPlaylistID expectedPlaylistID: String? = nil
    ) {
        let target = videoID
        let descriptor = FetchDescriptor<WatchHistoryEntry>(predicate: #Predicate { $0.videoID == target })
        guard let existing = try? modelContext.fetch(descriptor).first else { return }
        if let expectedPlaylistID, existing.playlistID != expectedPlaylistID { return }
        existing.playlistID = playlistID
        existing.playlistTitle = playlistTitle
        existing.playlistOriginRaw = playlistOrigin?.rawValue
        try? modelContext.save()
    }

    /// Backfills a legacy row's channel without reordering or losing progress.
    func updateWatchHistoryChannelID(videoID: String, channelID: String) {
        guard !channelID.isEmpty else { return }
        let target = videoID
        let descriptor = FetchDescriptor<WatchHistoryEntry>(predicate: #Predicate { $0.videoID == target })
        guard let existing = try? modelContext.fetch(descriptor).first else { return }
        existing.channelID = channelID
        try? modelContext.save()
    }

    /// Reads share the model actor with progress writes.
    func watchProgress(videoID: String) -> (position: TimeInterval, duration: TimeInterval)? {
        let target = videoID
        let descriptor = FetchDescriptor<WatchHistoryEntry>(predicate: #Predicate { $0.videoID == target })
        guard let existing = try? modelContext.fetch(descriptor).first else { return nil }
        return (existing.lastPosition, existing.duration)
    }

    func watchProgress(videoIDs: [String]) -> [String: Double] {
        var result: [String: Double] = [:]
        for videoID in Set(videoIDs) {
            let target = videoID
            let descriptor = FetchDescriptor<WatchHistoryEntry>(predicate: #Predicate { $0.videoID == target })
            guard let entry = try? modelContext.fetch(descriptor).first,
                  let progress = entry.resumableProgress else { continue }
            result[videoID] = progress
        }
        return result
    }

    /// Progress bars and watch-status filters in one history pass.
    func watchHistorySummary(videoIDs: [String]) -> WatchHistorySummary {
        var summary = WatchHistorySummary()
        for videoID in Set(videoIDs) {
            let target = videoID
            let descriptor = FetchDescriptor<WatchHistoryEntry>(predicate: #Predicate { $0.videoID == target })
            guard let entry = try? modelContext.fetch(descriptor).first else { continue }
            summary.statuses[videoID] = entry.watchStatus
            if let progress = entry.resumableProgress {
                summary.progress[videoID] = progress
            }
        }
        return summary
    }

    func fetchWatchHistory(offset: Int, limit: Int) -> [WatchHistorySnapshot] {
        var descriptor = FetchDescriptor<WatchHistoryEntry>(
            sortBy: [SortDescriptor(\WatchHistoryEntry.watchedAt, order: .reverse)]
        )
        descriptor.fetchOffset = max(0, offset)
        descriptor.fetchLimit = max(1, limit)
        let entries = (try? modelContext.fetch(descriptor)) ?? []
        return entries.map {
            WatchHistorySnapshot(
                videoID: $0.videoID,
                title: $0.title,
                channelName: $0.channelName,
                channelID: $0.channelID,
                thumbnailURL: $0.thumbnailURL,
                watchedAt: $0.watchedAt,
                lastPosition: $0.lastPosition,
                duration: $0.duration,
                playlistID: $0.playlistID,
                playlistTitle: $0.playlistTitle,
                playlistOriginRaw: $0.playlistOriginRaw,
                hiddenFromCarousel: $0.hiddenFromCarousel
            )
        }
    }

    func watchHistoryCount() -> Int {
        (try? modelContext.fetchCount(FetchDescriptor<WatchHistoryEntry>())) ?? 0
    }

    func allWatchHistory() -> [WatchHistorySnapshot] {
        fetchWatchHistory(offset: 0, limit: max(1, watchHistoryCount()))
    }

    func searchWatchHistory(_ query: String) -> [WatchHistorySnapshot] {
        let search = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !search.isEmpty else { return [] }
        // Filter on the model actor so localized matching works.
        return allWatchHistory().filter {
            $0.title.localizedStandardContains(search)
                || $0.channelName.localizedStandardContains(search)
        }
    }

    func replaceWatchHistory(
        with restored: [WatchHistorySnapshot],
        remappedLocalPlaylistIDs: [String: String] = [:]
    ) {
        for entry in (try? modelContext.fetch(FetchDescriptor<WatchHistoryEntry>())) ?? [] {
            modelContext.delete(entry)
        }
        try? modelContext.save()
        for item in restored {
            let playlistID: String?
            if item.playlistOrigin == .local, let oldID = item.playlistID {
                let bareID = oldID.hasPrefix("local:") ? String(oldID.dropFirst(6)) : oldID
                playlistID = remappedLocalPlaylistIDs[bareID].map { "local:\($0)" }
            } else {
                playlistID = item.playlistID
            }
            modelContext.insert(WatchHistoryEntry(
                videoID: item.videoID,
                title: item.title,
                channelName: item.channelName,
                channelID: item.channelID,
                thumbnailURL: item.thumbnailURL,
                watchedAt: item.watchedAt,
                lastPosition: item.lastPosition,
                duration: item.duration,
                playlistID: playlistID,
                playlistTitle: playlistID == nil ? nil : item.playlistTitle,
                playlistOriginRaw: playlistID == nil ? nil : item.playlistOriginRaw,
                hiddenFromCarousel: item.isHiddenFromCarousel
            ))
        }
        try? modelContext.save()
        NotificationCenter.default.post(name: .watchHistoryDidChange, object: nil)
    }

    func setHiddenFromCarousel(videoID: String, hidden: Bool) {
        let target = videoID
        let descriptor = FetchDescriptor<WatchHistoryEntry>(predicate: #Predicate { $0.videoID == target })
        guard let entry = try? modelContext.fetch(descriptor).first,
              entry.hiddenFromCarousel != hidden else { return }
        entry.hiddenFromCarousel = hidden
        try? modelContext.save()
        NotificationCenter.default.post(name: .watchHistoryDidChange, object: nil)
    }

    func deleteWatchHistory(videoID: String) {
        let target = videoID
        let descriptor = FetchDescriptor<WatchHistoryEntry>(predicate: #Predicate { $0.videoID == target })
        if let entry = try? modelContext.fetch(descriptor).first {
            modelContext.delete(entry)
            try? modelContext.save()
            NotificationCenter.default.post(name: .watchHistoryDidChange, object: nil)
        }
    }

    func clearWatchHistory() {
        let descriptor = FetchDescriptor<WatchHistoryEntry>()
        guard let entries = try? modelContext.fetch(descriptor) else { return }
        for entry in entries { modelContext.delete(entry) }
        try? modelContext.save()
        NotificationCenter.default.post(name: .watchHistoryDidChange, object: nil)
    }

    func clearWatchProgress() {
        let descriptor = FetchDescriptor<WatchHistoryEntry>()
        guard let entries = try? modelContext.fetch(descriptor), !entries.isEmpty else { return }
        for entry in entries { entry.lastPosition = 0 }
        try? modelContext.save()
        NotificationCenter.default.post(name: .watchHistoryDidChange, object: nil)
    }

    func clearWatchHistory(olderThan cutoff: Date) {
        let descriptor = FetchDescriptor<WatchHistoryEntry>(
            predicate: #Predicate { $0.watchedAt < cutoff }
        )
        guard let entries = try? modelContext.fetch(descriptor), !entries.isEmpty else { return }
        for entry in entries { modelContext.delete(entry) }
        try? modelContext.save()
        NotificationCenter.default.post(name: .watchHistoryDidChange, object: nil)
    }

}
