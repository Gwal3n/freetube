import Foundation
import SwiftData
import OSLog

/// Owns the SwiftData `ModelContainer`. Inject the container into the SwiftUI scene via
/// `.modelContainer(_:)` so any `@Query` view picks it up automatically.
@available(iOS 17.0, *)
nonisolated enum PersistenceController {
    static let log = AppLog(subsystem: "com.leshko.freetube", category: "Persistence")

    /// Timestamp of the last launch that had to start over, for Diagnostics.
    static let recoveredAtKey = "com.leshko.freetube.localDataResetAt"

    static let sharedContainer: ModelContainer = {
        // Downloads moved to file-system + xattr storage (`DownloadsStore`) — no `DownloadedVideo`
        // model registered here anymore. Existing installs with stale `DownloadedVideo` tables in
        // the on-disk SQLite store are left untouched; SwiftData ignores tables for models that
        // aren't in the active schema.
        let schema = Schema([
            WatchHistoryEntry.self,
            SearchHistoryEntry.self,
            FavoriteVideo.self,
            FavoritePlaylist.self,
            SubscriptionFeedEntry.self,
            LocalPlaylistRecord.self,
            LocalPlaylistVideoRecord.self,
            LocalPlaylistRefreshJob.self
        ])
        let config = ModelConfiguration(schema: schema)
        do {
            return try ModelContainer(for: schema, configurations: [config])
        } catch {
            log.fault("Failed to construct ModelContainer: \(String(describing: error), privacy: .public)")
        }

        // A store from another model shape can fail to migrate. Keep it for inspection and start a
        // fresh one rather than crashing on every launch for the life of the install.
        setAsideStores()
        do {
            let container = try ModelContainer(for: schema, configurations: [config])
            recordReset()
            return container
        } catch {
            log.fault("Failed to open a fresh ModelContainer: \(String(describing: error), privacy: .public)")
        }

        recordReset()
        let memoryConfig = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        return try! ModelContainer(for: schema, configurations: [memoryConfig])
    }()

    /// Moves every store file aside so the retry opens an empty one; the files stay for inspection.
    private static func setAsideStores() {
        let directory = URL.applicationSupportDirectory
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil
        ) else { return }
        let stamp = Int(Date().timeIntervalSince1970)
        for file in files {
            let name = file.lastPathComponent
            guard name.hasSuffix(".store") || name.hasSuffix(".store-shm") || name.hasSuffix(".store-wal") else {
                continue
            }
            let destination = directory.appendingPathComponent("\(name).unreadable-\(stamp)")
            if (try? FileManager.default.moveItem(at: file, to: destination)) != nil {
                log.notice("Set aside unreadable store file \(name, privacy: .public)")
            }
        }
    }

    private static func recordReset() {
        UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: recoveredAtKey)
    }
}
