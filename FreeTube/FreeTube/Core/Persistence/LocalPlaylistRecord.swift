import Foundation
import SwiftData

@available(iOS 17.0, *)
@Model
final class LocalPlaylistRecord {
    @Attribute(.unique) var playlistID: String
    var title: String
    var descriptionText: String?
    var createdAt: Date
    var updatedAt: Date
    var sourcePlaylistID: String?
    @Attribute(.externalStorage) var customArtworkData: Data?
    var metadataHydrationTotal: Int = 0
    var metadataHydrationProcessed: Int = 0
    var metadataHydrationFailures: Int = 0
    var sortPosition: Int = 0
    var isReferenceOnly: Bool = false
    var referenceVideoCount: Int?
    var referenceThumbnailURL: URL?
    var copiedFromPlaylistID: String?

    init(
        playlistID: String = UUID().uuidString,
        title: String,
        descriptionText: String? = nil,
        sourcePlaylistID: String? = nil,
        isReferenceOnly: Bool = false,
        referenceVideoCount: Int? = nil,
        referenceThumbnailURL: URL? = nil,
        copiedFromPlaylistID: String? = nil
    ) {
        self.playlistID = playlistID
        self.title = title
        self.descriptionText = descriptionText
        createdAt = .now
        updatedAt = .now
        self.sourcePlaylistID = sourcePlaylistID
        metadataHydrationTotal = 0
        metadataHydrationProcessed = 0
        metadataHydrationFailures = 0
        sortPosition = 0
        self.isReferenceOnly = isReferenceOnly
        self.referenceVideoCount = referenceVideoCount
        self.referenceThumbnailURL = referenceThumbnailURL
        self.copiedFromPlaylistID = copiedFromPlaylistID
    }
}
