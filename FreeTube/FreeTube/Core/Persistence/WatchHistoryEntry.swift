import Foundation
import SwiftData

nonisolated extension Notification.Name {
    static let watchHistoryDidChange = Notification.Name("com.leshko.freetube.watchHistoryDidChange")
}

@available(iOS 17.0, *)
@Model
final class WatchHistoryEntry {
    @Attribute(.unique) var videoID: String
    var title: String
    var channelName: String
    /// Optional so existing SwiftData stores can migrate without resolving every video.
    var channelID: String? = nil
    var thumbnailURL: URL?
    var watchedAt: Date
    var lastPosition: TimeInterval
    /// Cached duration for progress bars / resume; 0 on pre-migration rows.
    var duration: TimeInterval = 0
    var playlistID: String? = nil
    var playlistTitle: String? = nil
    var playlistOriginRaw: String? = nil
    var hiddenFromCarousel: Bool = false

    init(
        videoID: String,
        title: String,
        channelName: String,
        channelID: String? = nil,
        thumbnailURL: URL?,
        watchedAt: Date = .now,
        lastPosition: TimeInterval = 0,
        duration: TimeInterval = 0,
        playlistID: String? = nil,
        playlistTitle: String? = nil,
        playlistOriginRaw: String? = nil,
        hiddenFromCarousel: Bool = false
    ) {
        self.videoID = videoID
        self.title = title
        self.channelName = channelName
        self.channelID = channelID
        self.thumbnailURL = thumbnailURL
        self.watchedAt = watchedAt
        self.lastPosition = lastPosition
        self.duration = duration
        self.playlistID = playlistID
        self.playlistTitle = playlistTitle
        self.playlistOriginRaw = playlistOriginRaw
        self.hiddenFromCarousel = hiddenFromCarousel
    }
}

@available(iOS 17.0, *)
extension WatchHistoryEntry {
    /// The same eligibility rules used when playback restores a saved position.
    var resumableProgress: Double? {
        guard lastPosition.isFinite,
              duration.isFinite,
              lastPosition >= 10,
              duration > 0,
              duration - lastPosition >= 30,
              lastPosition < duration * 0.95 else { return nil }
        return lastPosition / duration
    }

    /// Browse filters classify saved progress separately from resume eligibility. Near-end videos
    /// may not resume, but should not be called finished until they reach 95% of their duration.
    var watchStatus: WatchHistoryStatus {
        guard lastPosition.isFinite, duration.isFinite, duration > 0 else { return .watched }
        if lastPosition >= duration * 0.95 { return .finished }
        if lastPosition >= min(duration * 0.05, 10) { return .partial }
        return .watched
    }
}

nonisolated enum WatchHistoryStatus: Sendable, Equatable {
    case watched
    case partial
    case finished
}

nonisolated struct WatchHistorySummary: Sendable {
    var progress: [String: Double] = [:]
    var statuses: [String: WatchHistoryStatus] = [:]
}

/// Sendable read model used by the paginated History UI. SwiftData model instances stay bound to
/// their model context and never cross the persistence actor boundary.
nonisolated struct WatchHistorySnapshot: Identifiable, Sendable, Codable {
    var id: String { videoID }
    let videoID: String
    let title: String
    let channelName: String
    /// Missing from older backups; synthesized Codable decodes a missing optional as nil.
    let channelID: String?
    let thumbnailURL: URL?
    let watchedAt: Date
    let lastPosition: TimeInterval
    let duration: TimeInterval
    /// Missing from older backups; nil means this entry opens as a standalone video.
    var playlistID: String? = nil
    var playlistTitle: String? = nil
    var playlistOriginRaw: String? = nil
    var hiddenFromCarousel: Bool? = nil

    var playlistOrigin: PlaylistPlaybackOrigin? {
        playlistOriginRaw.flatMap(PlaylistPlaybackOrigin.init(rawValue:))
    }

    var isHiddenFromCarousel: Bool {
        hiddenFromCarousel ?? false
    }

    var resumableProgress: Double? {
        guard lastPosition.isFinite,
              duration.isFinite,
              lastPosition >= 10,
              duration > 0,
              duration - lastPosition >= 30,
              lastPosition < duration * 0.95 else { return nil }
        return lastPosition / duration
    }

    var watchStatus: WatchHistoryStatus {
        guard lastPosition.isFinite, duration.isFinite, duration > 0 else { return .watched }
        if lastPosition >= duration * 0.95 { return .finished }
        if lastPosition >= min(duration * 0.05, 10) { return .partial }
        return .watched
    }
}
