import Foundation

nonisolated struct LocalPlaylistSnapshot: Identifiable, Hashable, Sendable {
    let id: String
    let title: String
    let descriptionText: String?
    let sourcePlaylistID: String?
    let videoCount: Int
    let thumbnailURL: URL?
    let customArtworkData: Data?
    let updatedAt: Date
    let metadataHydrationTotal: Int
    let metadataHydrationProcessed: Int
    let metadataHydrationFailures: Int
    let metadataRefreshTotal: Int
    let metadataRefreshProcessed: Int
    let metadataRefreshFailures: Int
    /// Saved from YouTube as a live reference rather than a copied video list.
    let isReferenceOnly: Bool

    var isSavedFromYouTube: Bool { sourcePlaylistID != nil }
    var isHydratingMetadata: Bool {
        metadataHydrationTotal > 0 && metadataHydrationProcessed < metadataHydrationTotal
    }
    var isRefreshingMetadata: Bool {
        metadataRefreshTotal > 0 && metadataRefreshProcessed < metadataRefreshTotal
    }
}
