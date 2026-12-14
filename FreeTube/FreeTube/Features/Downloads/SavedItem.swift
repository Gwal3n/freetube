import Foundation

/// Row data for the "Saved on device" list, backed by each file's xattr metadata.
@available(iOS 17.0, *)
nonisolated struct SavedItem: Identifiable {
    let id: String
    let videoID: String
    let title: String
    let channelName: String
    let fileURL: URL
    let fileSize: Int64
    let modifiedAt: Date
    let thumbnailData: Data?
    /// Pre-resolved duration, used as a sort key.
    let duration: TimeInterval?
    /// Set to the original pasted URL for legacy Link downloads.
    let originalURL: String?
    /// Folder this download is filed in, or nil when it sits at the top level.
    let folder: String?

    /// Convenience flag: true when this row came from the former Link downloader. Drives tap and
    /// menu behavior in `DownloadsScreen` so we don't accidentally route an Instagram
    /// download through the YouTube resolver.
    var isFromURL: Bool { originalURL != nil }

    init(from entry: DownloadEntry) {
        let fallbackID = entry.fileURL.deletingPathExtension().lastPathComponent
        self.fileURL = entry.fileURL
        self.fileSize = entry.fileSize
        self.duration = entry.duration
        if let m = entry.metadata {
            self.id = m.videoID
            self.videoID = m.videoID
            self.title = m.title
            self.channelName = m.channelName
            self.modifiedAt = m.downloadedAt
            self.thumbnailData = m.thumbnailData
            self.originalURL = m.originalURL
            self.folder = m.folder
        } else {
            // Orphan: file with no metadata xattr. Surface with filename as title so the
            // user can still identify and play it.
            self.id = fallbackID
            self.videoID = fallbackID
            self.title = fallbackID
            self.channelName = ""
            self.modifiedAt = entry.modifiedAt
            self.thumbnailData = nil
            self.originalURL = nil
            self.folder = nil
        }
    }
}
