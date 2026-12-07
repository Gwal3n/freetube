import Foundation

nonisolated struct Playlist: Identifiable, Hashable, Sendable {
    let id: String
    let title: String
    let channelID: String?
    let channelName: String?
    let thumbnailURL: URL?
    let videoCount: Int?
    /// Total view count for the playlist (sum of plays across all videos in it). Only populated
    /// by `PlaylistService.fetchPlaylist` — search/channel listings don't carry this number.
    let viewCount: Int?
    let descriptionText: String?
    let isOwnedByUser: Bool
}

nonisolated extension Playlist {
    /// YouTube Mixes (`RD…` list IDs) are generated and open-ended; their reported video
    /// count is meaningless, often zero. `RDCLAK…` lists are finite YouTube Music albums.
    var isMix: Bool {
        let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.hasPrefix("RD") && !trimmed.hasPrefix("RDCLAK")
    }

    var youtubeURL: URL? {
        let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
        let bare = trimmed.hasPrefix("VL") ? String(trimmed.dropFirst(2)) : trimmed
        guard !bare.isEmpty else { return nil }
        var components = URLComponents(string: "https://www.youtube.com/playlist")
        components?.queryItems = [URLQueryItem(name: "list", value: bare)]
        return components?.url
    }

    /// Convenience initializer that defaults `viewCount` to nil so existing call sites
    /// (mappers from search results, channel tabs, etc.) keep compiling without each one
    /// being updated to pass an unknown view count.
    init(
        id: String,
        title: String,
        channelID: String?,
        channelName: String?,
        thumbnailURL: URL?,
        videoCount: Int?,
        descriptionText: String?,
        isOwnedByUser: Bool
    ) {
        self.init(
            id: id,
            title: title,
            channelID: channelID,
            channelName: channelName,
            thumbnailURL: thumbnailURL,
            videoCount: videoCount,
            viewCount: nil,
            descriptionText: descriptionText,
            isOwnedByUser: isOwnedByUser
        )
    }
}

struct PlaylistDetails: Sendable {
    let playlist: Playlist
    let videos: [Video]
    let continuationToken: String?
}
