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
    /// Timestamp of the last launch that ran without the on-disk store, for Diagnostics.
    static let unavailableAtKey = "com.leshko.freetube.localDataUnavailableAt"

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
            guard isMigrationFailure(error) else {
                // Transient failure: keep the store on disk and run this session from memory so the
                // next launch still finds the user's data.
                markUnavailable()
                return inMemoryContainer(schema: schema)
            }
        }

        // The model no longer matches the store. Keep it for inspection, then start a fresh one
        // rather than crashing on every launch for the life of the install.
        setAsideStores()
        do {
            let container = try ModelContainer(for: schema, configurations: [config])
            UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: recoveredAtKey)
            return container
        } catch {
            log.fault("Failed to open a fresh ModelContainer: \(String(describing: error), privacy: .public)")
        }

        markUnavailable()
        return inMemoryContainer(schema: schema)
    }()

    /// SwiftData reports a store the model cannot read as Cocoa 134110, sometimes wrapped.
    private static func isMigrationFailure(_ error: Error) -> Bool {
        let nsError = error as NSError
        if nsError.domain == NSCocoaErrorDomain, nsError.code == 134110 { return true }
        guard let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? NSError else { return false }
        return underlying.domain == NSCocoaErrorDomain && underlying.code == 134110
    }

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

    private static func inMemoryContainer(schema: Schema) -> ModelContainer {
        let memoryConfig = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        return try! ModelContainer(for: schema, configurations: [memoryConfig])
    }

    private static func markUnavailable() {
        UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: unavailableAtKey)
    }
}
