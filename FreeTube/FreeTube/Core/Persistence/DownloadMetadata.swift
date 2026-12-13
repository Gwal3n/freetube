import Foundation

/// Binary-plist xattr payload for a downloaded media file (URL/size come from the filesystem).
nonisolated struct DownloadMetadata: Codable, Sendable {
    let videoID: String
    let title: String
    let channelName: String
    /// `"youtube"`, legacy `"ytdl"`, or `"url-fetch"`.
    let formatID: String
    let downloadedAt: Date
    let originalURL: String?
    let thumbnailData: Data?
    /// Baked at write time so list bodies never probe AVURLAsset.
    let duration: TimeInterval?
    /// Folder the user filed this download in. Folders exist while a download uses them.
    var folder: String?

    func withFolder(_ folder: String?) -> DownloadMetadata {
        var copy = self
        copy.folder = folder
        return copy
    }
}
