import AVFoundation
import Foundation
import Observation
import OSLog
import UIKit

/// File-system + xattr download index for `Documents` media. Refreshes on app mutations.
@available(iOS 17.0, *)
@Observable
@MainActor
final class DownloadsStore {
    static let shared = DownloadsStore()

    nonisolated static let didChange = Notification.Name("com.leshko.freetube.downloadsDidChange")

    nonisolated static let metadataXattrKey = "com.leshko.freetube.downloadMetadata"

    nonisolated static let thumbnailMaxWidth: CGFloat = 200
    nonisolated static let thumbnailJpegQuality: CGFloat = 0.55

    private(set) var entries: [DownloadEntry] = []
    private(set) var isScanning: Bool = false

    @ObservationIgnored private let log = AppLog(subsystem: "com.leshko.freetube", category: "DownloadsStore")
    @ObservationIgnored private var notificationObserver: NSObjectProtocol?
    @ObservationIgnored private var scanTask: Task<Void, Never>?

    private init() {
        Self.migrateLegacyDownloadsFolder()
        notificationObserver = NotificationCenter.default.addObserver(
            forName: Self.didChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            Task { @MainActor in self.refresh() }
        }
        refresh()
    }

    private nonisolated static func migrateLegacyDownloadsFolder() {
        let docs = downloadsDirectory()
        let legacy = docs.appendingPathComponent("Downloads", isDirectory: true)
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: legacy.path, isDirectory: &isDir), isDir.boolValue else { return }
        let contents = (try? FileManager.default.contentsOfDirectory(at: legacy, includingPropertiesForKeys: nil)) ?? []
        for url in contents {
            let dest = docs.appendingPathComponent(url.lastPathComponent)
            try? FileManager.default.moveItem(at: url, to: dest)
        }
        try? FileManager.default.removeItem(at: legacy)
    }

    deinit {
        scanTask?.cancel()
        if let token = notificationObserver {
            NotificationCenter.default.removeObserver(token)
        }
    }

    // MARK: - Read

    func refresh() {
        scanTask?.cancel()
        isScanning = true
        scanTask = Task.detached(priority: .utility) { [weak self] in
            let scanned = await Self.scanDirectory()
            guard !Task.isCancelled, let store = self else { return }
            await MainActor.run {
                store.entries = scanned
                store.isScanning = false
                store.log.debug("refresh: \(scanned.count, privacy: .public) entries from \(Self.downloadsDirectory().path, privacy: .public)")
            }
        }
    }

    private nonisolated static func scanDirectory() async -> [DownloadEntry] {
        let dir = downloadsDirectory()
        let fileURLs = (try? FileManager.default.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        )) ?? []
        let mediaURLs = fileURLs.filter { ["mp4", "m4a", "mp3", "webm", "opus"].contains($0.pathExtension.lowercased()) }
        var entries: [DownloadEntry] = []
        entries.reserveCapacity(mediaURLs.count)
        for url in mediaURLs {
            if let entry = await makeEntry(from: url) { entries.append(entry) }
        }
        return entries.sorted { $0.sortDate > $1.sortDate }
    }

    func thumbnail(forVideoID videoID: String) -> Data? {
        entries.first { $0.metadata?.videoID == videoID }?.metadata?.thumbnailData
    }

    func metadata(at fileURL: URL) -> DownloadMetadata? {
        if let cached = entries.first(where: { $0.fileURL == fileURL }) {
            return cached.metadata
        }
        return Self.readMetadata(at: fileURL)
    }

    var folders: [String] {
        Set(entries.compactMap { $0.folder })
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    func move(at fileURL: URL, to folder: String?) {
        if Self.apply(folder: folder, at: fileURL, seedTitle: fileURL.deletingPathExtension().lastPathComponent) {
            log.info("moved \(fileURL.lastPathComponent, privacy: .public) to folder \(folder ?? "none", privacy: .public)")
        } else {
            log.error("move failed for \(fileURL.lastPathComponent, privacy: .public) to folder \(folder ?? "none", privacy: .public)")
        }
        NotificationCenter.default.post(name: Self.didChange, object: nil)
    }

    func moveAll(inFolder folder: String, to newName: String?) async {
        let fileURLs = entries.filter { $0.folder == folder }.map(\.fileURL)
        guard !fileURLs.isEmpty else { return }
        let moved = await Task.detached(priority: .utility) {
            fileURLs.filter { Self.apply(folder: newName, at: $0, seedTitle: nil) }.count
        }.value
        log.info("moved \(moved, privacy: .public) of \(fileURLs.count, privacy: .public) downloads to folder \(newName ?? "none", privacy: .public)")
        NotificationCenter.default.post(name: Self.didChange, object: nil)
    }

    // MARK: - Write

    func write(
        videoID: String,
        title: String,
        channelName: String,
        formatID: String,
        originalURL: String?,
        rawThumbnail: Data?,
        folder: String? = nil,
        at fileURL: URL
    ) async {
        await Task.detached(priority: .utility) {
            let thumb = rawThumbnail.flatMap(Self.compressedThumbnail(_:))
            let duration = await Self.readDuration(at: fileURL)
            let metadata = DownloadMetadata(
                videoID: videoID,
                title: title,
                channelName: channelName,
                formatID: formatID,
                downloadedAt: .now,
                originalURL: originalURL,
                thumbnailData: thumb,
                duration: duration,
                folder: folder
            )
            do {
                let blob = try PropertyListEncoder().encode(metadata)
                try FileXattr.write(blob, key: Self.metadataXattrKey, at: fileURL)
            } catch {
            }
            await MainActor.run {
                NotificationCenter.default.post(name: Self.didChange, object: nil)
            }
        }.value
    }

    func delete(at fileURL: URL) {
        do {
            try FileManager.default.removeItem(at: fileURL)
            if fileURL.pathExtension.lowercased() == "mp4" {
                let videoID = fileURL.deletingPathExtension().lastPathComponent
                Task { await OfflineCaptionStore.shared.delete(for: videoID) }
            }
            log.info("deleted \(fileURL.lastPathComponent, privacy: .public)")
        } catch {
            log.error("delete failed for \(fileURL.lastPathComponent, privacy: .public): \(String(describing: error), privacy: .public)")
        }
        NotificationCenter.default.post(name: Self.didChange, object: nil)
    }

    func deleteFiles(at urls: [URL]) async -> Bool {
        let failed = await Task.detached(priority: .utility) {
            var failures: [String] = []
            for url in urls {
                guard FileManager.default.fileExists(atPath: url.path) else { continue }
                do {
                    try FileManager.default.removeItem(at: url)
                } catch {
                    failures.append(url.lastPathComponent)
                }
            }
            return failures
        }.value
        for url in urls where !FileManager.default.fileExists(atPath: url.path) && url.pathExtension.lowercased() == "mp4" {
            await OfflineCaptionStore.shared.delete(for: url.deletingPathExtension().lastPathComponent)
        }
        NotificationCenter.default.post(name: Self.didChange, object: nil)
        if !failed.isEmpty {
            log.error("playlist deletion failed for \(failed.joined(separator: ", "), privacy: .public)")
        }
        return failed.isEmpty
    }

    // MARK: - Internals

    nonisolated static func downloadsDirectory() -> URL {
        AppDirectories.documents
    }

    private nonisolated static func makeEntry(from url: URL) async -> DownloadEntry? {
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        let size = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
        let mtime = (attrs?[.modificationDate] as? Date) ?? .distantPast
        let metadata = readMetadata(at: url)
        let duration: TimeInterval?
        if let stored = metadata?.duration {
            duration = stored
        } else {
            duration = await readDuration(at: url)
        }
        return DownloadEntry(
            fileURL: url,
            metadata: metadata,
            fileSize: size,
            modifiedAt: mtime,
            duration: duration
        )
    }

    private nonisolated static func readMetadata(at url: URL) -> DownloadMetadata? {
        guard let blob = FileXattr.read(key: metadataXattrKey, at: url) else { return nil }
        return try? PropertyListDecoder().decode(DownloadMetadata.self, from: blob)
    }

    private nonisolated static func apply(folder: String?, at fileURL: URL, seedTitle: String?) -> Bool {
        let metadata: DownloadMetadata
        if let stored = readMetadata(at: fileURL) {
            metadata = stored.withFolder(folder)
        } else {
            guard folder != nil else { return true }
            guard let seedTitle else { return false }
            let attributes = try? FileManager.default.attributesOfItem(atPath: fileURL.path)
            metadata = DownloadMetadata(
                videoID: fileURL.deletingPathExtension().lastPathComponent,
                title: seedTitle,
                channelName: "",
                formatID: "manual",
                downloadedAt: (attributes?[.modificationDate] as? Date) ?? .now,
                originalURL: nil,
                thumbnailData: nil,
                duration: nil,
                folder: folder
            )
        }
        do {
            let blob = try PropertyListEncoder().encode(metadata)
            try FileXattr.write(blob, key: metadataXattrKey, at: fileURL)
            return true
        } catch {
            return false
        }
    }

    nonisolated static func readDuration(at url: URL) async -> TimeInterval? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let asset = AVURLAsset(url: url)
        guard let duration = try? await asset.load(.duration) else { return nil }
        let seconds = duration.seconds
        return (seconds.isFinite && seconds > 0) ? seconds : nil
    }

    private nonisolated static func compressedThumbnail(_ raw: Data) -> Data? {
        guard let image = UIImage(data: raw) else { return nil }
        let maxW = thumbnailMaxWidth
        let scale = min(1, maxW / max(image.size.width, 1))
        let target = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        let renderer = UIGraphicsImageRenderer(size: target)
        let resized = renderer.image { _ in image.draw(in: CGRect(origin: .zero, size: target)) }
        return resized.jpegData(compressionQuality: thumbnailJpegQuality)
    }

    nonisolated static func scrubSensitiveOriginalURLsOffMain() -> Int {
        let dir = downloadsDirectory()
        let fileURLs = (try? FileManager.default.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        )) ?? []
        let media = fileURLs.filter {
            ["mp4", "m4a", "mp3", "webm", "opus"].contains($0.pathExtension.lowercased())
        }
        var scrubbed = 0
        for fileURL in media {
            guard let metadata = readMetadata(at: fileURL),
                  let original = metadata.originalURL,
                  SecurityHardening.isSensitiveMediaURLString(original) else { continue }
            let cleaned = DownloadMetadata(
                videoID: metadata.videoID,
                title: metadata.title,
                channelName: metadata.channelName,
                formatID: metadata.formatID,
                downloadedAt: metadata.downloadedAt,
                originalURL: nil,
                thumbnailData: metadata.thumbnailData,
                duration: metadata.duration,
                folder: metadata.folder
            )
            do {
                let blob = try PropertyListEncoder().encode(cleaned)
                try FileXattr.write(blob, key: metadataXattrKey, at: fileURL)
                scrubbed += 1
            } catch {
                continue
            }
        }
        return scrubbed
    }
}

/// Filesystem scan row. Missing metadata → orphan (filename as title).
@available(iOS 17.0, *)
struct DownloadEntry: Identifiable, Sendable {
    let fileURL: URL
    let metadata: DownloadMetadata?
    let fileSize: Int64
    let modifiedAt: Date
    let duration: TimeInterval?

    var id: String { fileURL.path }
    var videoID: String { metadata?.videoID ?? fileURL.deletingPathExtension().lastPathComponent }
    var folder: String? { metadata?.folder }

    nonisolated var sortDate: Date { metadata?.downloadedAt ?? modifiedAt }
}
