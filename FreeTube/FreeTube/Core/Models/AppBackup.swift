import Foundation

struct AppBackup: Codable, Sendable {
    let formatVersion: Int
    let exportedAt: Date
    let settings: [String: SettingValue]
    let subscriptions: [LocalSubscription]
    let playlists: [PlaylistRecord]
    let watchHistory: [WatchHistorySnapshot]
    let searchHistory: [SearchRecord]
    let favoriteVideos: [FavoriteVideoRecord]
    let favoritePlaylists: [FavoritePlaylistRecord]
    /// Optional so backups made before subscription groups remain importable.
    var subscriptionGroups: [SubscriptionGroup]? = nil
    /// Optional so backups made before timestamp bookmarks remain importable.
    var savedMoments: [SavedMoment]? = nil

    enum SettingValue: Codable, Sendable {
        case boolean(Bool)
        case integer(Int)
        case number(Double)
        case text(String)
    }

    struct PlaylistRecord: Codable, Sendable {
        /// Optional so backups made before History stored playlist context still decode.
        var localID: String? = nil
        let title: String
        let descriptionText: String?
        let sourcePlaylistID: String?
        let videos: [Video]
        /// Optional so older backups and playlist archives remain importable.
        var customArtworkData: Data? = nil
        /// Optional reference-playlist listing data so saved public playlists survive restores.
        var isReferenceOnly: Bool? = nil
        var referenceVideoCount: Int? = nil
        var referenceThumbnailURL: URL? = nil
    }

    struct SearchRecord: Codable, Sendable {
        let query: String
        let searchedAt: Date
    }

    struct FavoriteVideoRecord: Codable, Sendable {
        let videoID: String
        let title: String
        let channelName: String
        let thumbnailURL: URL?
        let savedAt: Date
    }

    struct FavoritePlaylistRecord: Codable, Sendable {
        let playlistID: String
        let title: String
        let channelName: String
        let thumbnailURL: URL?
        let videoCount: Int?
        let savedAt: Date
    }
}
