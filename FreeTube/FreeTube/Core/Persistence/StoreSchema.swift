import Foundation
import SwiftData

/// The models as the store was first versioned. Frozen: a model change adds `StoreSchemaV2` and a
/// `MigrationStage` to `StoreMigrationPlan`, so existing stores upgrade in place.
@available(iOS 17.0, *)
nonisolated enum StoreSchemaV1: VersionedSchema {
    static var versionIdentifier = Schema.Version(1, 0, 0)

    static var models: [any PersistentModel.Type] {
        [
            WatchHistoryEntry.self,
            SearchHistoryEntry.self,
            FavoriteVideo.self,
            FavoritePlaylist.self,
            SubscriptionFeedEntry.self,
            LocalPlaylistRecord.self,
            LocalPlaylistVideoRecord.self,
            LocalPlaylistRefreshJob.self
        ]
    }
}

@available(iOS 17.0, *)
nonisolated enum StoreMigrationPlan: SchemaMigrationPlan {
    static var schemas: [any VersionedSchema.Type] {
        [StoreSchemaV1.self]
    }

    static var stages: [MigrationStage] {
        []
    }
}
