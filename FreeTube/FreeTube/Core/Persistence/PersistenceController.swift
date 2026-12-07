import Foundation
import SwiftData
import OSLog

/// Owns the SwiftData `ModelContainer`. Inject the container into the SwiftUI scene via
/// `.modelContainer(_:)` so any `@Query` view picks it up automatically.
@available(iOS 17.0, *)
nonisolated enum PersistenceController {
    static let log = AppLog(subsystem: "com.leshko.freetube", category: "Persistence")

    static let sharedContainer: ModelContainer = {
        // Downloads moved to file-system + xattr storage (`DownloadsStore`) — no `DownloadedVideo`
        // model registered here anymore. Existing installs with stale `DownloadedVideo` tables in
        // the on-disk SQLite store are left untouched; SwiftData ignores tables for models that
        // aren't in the active schema.
        let schema = Schema(versionedSchema: StoreSchemaV1.self)
        do {
            return try ModelContainer(
                for: schema,
                migrationPlan: StoreMigrationPlan.self,
                configurations: [ModelConfiguration(schema: schema)]
            )
        } catch {
            // The store file is never moved or deleted here: a later build may be able to open it.
            // This session runs in memory, so what it writes does not survive a relaunch.
            log.fault("Failed to open the store, running in memory: \(String(describing: error), privacy: .public)")
            return try! ModelContainer(
                for: schema,
                configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)]
            )
        }
    }()
}
