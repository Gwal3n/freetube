import Foundation
import OSLog

/// In-memory cache of resolved direct stream URLs. Per CLAUDE.md §2/§7: signed URLs are sensitive
/// and time-limited — they never touch disk. Entries expire within 30 minutes and the cache
/// retains only a bounded number of recently used resolutions, including storyboard metadata.
actor StreamURLCache {
    static let shared = StreamURLCache()

    struct Key: Hashable {
        let videoID: String
        let formatID: String
    }

    private struct Entry {
        let url: URL
        let audioURL: URL?
        let mediaKind: NativeStreamResult.MediaKind
        let storyboard: VideoStoryboard?
        let captionTracks: [VideoCaptionTrack]
        let originalAudioLanguageCode: String?
        let originalTitle: String?
        let mimeTypeOverride: String?
        let availableAt: Date?
        let expiresAt: Date
        var lastAccess: UInt64
    }

    private var entries: [Key: Entry] = [:]
    private var accessCounter: UInt64 = 0
    private let ttl: TimeInterval
    private let capacity: Int
    private let log = AppLog(subsystem: "com.leshko.freetube", category: "StreamURLCache")

    init(ttl: TimeInterval = 30 * 60, capacity: Int = 64) {
        self.ttl = min(max(ttl, 0), 30 * 60)
        self.capacity = max(1, capacity)
    }

    func get(videoID: String, formatID: String) -> URL? {
        getEntry(videoID: videoID, formatID: formatID)?.url
    }

    func getEntry(
        videoID: String,
        formatID: String
    ) -> (url: URL, audioURL: URL?, mediaKind: NativeStreamResult.MediaKind, storyboard: VideoStoryboard?, captionTracks: [VideoCaptionTrack], originalAudioLanguageCode: String?, originalTitle: String?, mimeTypeOverride: String?, availableAt: Date?)? {
        let key = Key(videoID: videoID, formatID: formatID)
        guard var entry = entries[key] else { return nil }
        if entry.expiresAt <= .now {
            entries[key] = nil
            return nil
        }
        accessCounter &+= 1
        entry.lastAccess = accessCounter
        entries[key] = entry
        return (entry.url, entry.audioURL, entry.mediaKind, entry.storyboard, entry.captionTracks, entry.originalAudioLanguageCode, entry.originalTitle, entry.mimeTypeOverride, entry.availableAt)
    }

    func set(
        videoID: String,
        formatID: String,
        url: URL,
        audioURL: URL? = nil,
        mediaKind: NativeStreamResult.MediaKind? = nil,
        storyboard: VideoStoryboard? = nil,
        captionTracks: [VideoCaptionTrack] = [],
        originalAudioLanguageCode: String? = nil,
        originalTitle: String? = nil,
        mimeTypeOverride: String? = nil,
        availableAt: Date? = nil
    ) {
        let key = Key(videoID: videoID, formatID: formatID)
        let now = Date.now
        entries = entries.filter { $0.value.expiresAt > now }
        accessCounter &+= 1
        entries[key] = Entry(
            url: url,
            audioURL: audioURL,
            mediaKind: mediaKind ?? (audioURL == nil ? .direct : .paired),
            storyboard: storyboard,
            captionTracks: captionTracks,
            originalAudioLanguageCode: originalAudioLanguageCode,
            originalTitle: originalTitle,
            mimeTypeOverride: mimeTypeOverride,
            availableAt: availableAt,
            expiresAt: now.addingTimeInterval(ttl),
            lastAccess: accessCounter
        )
        if entries.count > capacity,
           let leastRecentlyUsed = entries.min(by: { $0.value.lastAccess < $1.value.lastAccess })?.key {
            entries[leastRecentlyUsed] = nil
        }
        log.debug("Cached stream URL for \(videoID, privacy: .public)/\(formatID, privacy: .public)")
    }

    func remove(videoID: String, formatID: String) {
        entries[Key(videoID: videoID, formatID: formatID)] = nil
        log.debug("Invalidated stream URL for \(videoID, privacy: .public)/\(formatID, privacy: .public)")
    }

    /// Explicit playback retry must not reuse a signed URL that just failed. Leave other videos'
    /// warm resolutions alone so one failed item cannot slow unrelated playback.
    func removeAll(videoID: String) {
        entries = entries.filter { $0.key.videoID != videoID }
        log.debug("Invalidated cached stream URLs for \(videoID, privacy: .public)")
    }

    func purge() {
        entries.removeAll()
        accessCounter = 0
    }
}
