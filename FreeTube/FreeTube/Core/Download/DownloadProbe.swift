import AVFoundation
import Foundation

/// Temporary probe. Answers one question: can AVFoundation download a YouTube HLS manifest and
/// export a playable MP4 without the segment downloader and ffmpeg? Runs once at launch.
/// Remove this file and its `AppEnvironment` call once the download path is decided.
@available(iOS 17.0, *)
nonisolated enum DownloadProbe {
    private static let log = AppLog(subsystem: "com.leshko.freetube", category: "DownloadProbe")

    /// A stable public video. The manifest is resolved the same way a download resolves it.
    private static let probeVideo = Video(
        id: "dQw4w9WgXcQ",
        title: "Probe",
        channelID: "UC38IQsAvIsxxjztdMZQtwHA",
        channelName: "Probe",
        channelThumbnailURL: nil,
        thumbnailURL: nil,
        duration: 213,
        viewCount: nil,
        publishedAt: nil,
        descriptionSnippet: nil,
        isLive: false,
        isShort: false
    )

    static func run() async {
        let completionKey = "downloadProbe.completedAt"
        guard UserDefaults.standard.object(forKey: completionKey) == nil else {
            log.debug("probe skipped: already completed on this install")
            return
        }
        log.notice("probe start: AVAssetDownloadTask against a resolved YouTube HLS manifest")
        let started = Date()
        do {
            let resolved = try await NativeStreamService().resolve(video: probeVideo, quality: .p360)
            guard resolved.mediaKind == .hls else {
                log.notice("probe skipped: resolver returned kind=\(String(describing: resolved.mediaKind)) for a 360p download")
                return
            }
            log.info("probe manifest resolved kind=hls in \(seconds(Date().timeIntervalSince(started)))s")
            await runAVFoundation(resolved.url)
        } catch {
            log.error("probe resolution failed: \(error, privacy: .public)")
        }
    }

    private static func runAVFoundation(_ manifest: URL) async {
        let started = Date()
        let package: URL
        do {
            package = try await AssetDownloadProbe(log: log).download(manifest)
        } catch {
            log.error("probe: AVAssetDownloadTask failed after \(seconds(Date().timeIntervalSince(started)))s: \(error, privacy: .public)")
            return
        }
        defer { try? FileManager.default.removeItem(at: package) }

        let elapsed = Date().timeIntervalSince(started)
        let bytes = byteCount(package)
        let rate = elapsed > 0 ? Double(bytes) / elapsed / 1_048_576 : 0
        log.info("probe: downloaded \(bytes) bytes in \(seconds(elapsed))s (\(String(format: "%.2f", rate)) MB/s)")

        let asset = AVURLAsset(url: package)
        let packageDuration = (try? await asset.load(.duration))?.seconds ?? -1
        let packageTracks = (try? await asset.load(.tracks)) ?? []
        var videoTracks = 0
        var audioTracks = 0
        var pictureSize = CGSize.zero
        for track in packageTracks {
            if track.mediaType == .video {
                videoTracks += 1
                pictureSize = (try? await track.load(.naturalSize)) ?? pictureSize
            } else if track.mediaType == .audio {
                audioTracks += 1
            }
        }
        log.info("probe: package duration=\(seconds(packageDuration))s videoTracks=\(videoTracks) audioTracks=\(audioTracks) picture=\(Int(pictureSize.width))x\(Int(pictureSize.height))")

        let output = FileManager.default.temporaryDirectory.appendingPathComponent("probe-export.mp4")
        try? FileManager.default.removeItem(at: output)
        defer { try? FileManager.default.removeItem(at: output) }
        guard let exporter = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetPassthrough) else {
            log.error("probe: no passthrough exporter for the downloaded package")
            return
        }
        exporter.outputURL = output
        exporter.outputFileType = .mp4
        exporter.shouldOptimizeForNetworkUse = true
        let exportStarted = Date()
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            exporter.exportAsynchronously { continuation.resume() }
        }
        guard exporter.status == .completed else {
            log.error("probe: export failed status=\(exporter.status.rawValue) hasError=\(exporter.error != nil)")
            return
        }

        let exported = AVURLAsset(url: output)
        let exportedDuration = (try? await exported.load(.duration))?.seconds ?? -1
        let exportedTracks = (try? await exported.load(.tracks)) ?? []
        let exportedBytes = byteCount(output)
        let drift = abs(exportedDuration - packageDuration)
        log.info("probe: export ok in \(seconds(Date().timeIntervalSince(exportStarted)))s duration=\(seconds(exportedDuration))s drift=\(seconds(drift))s tracks=\(exportedTracks.count) bytes=\(exportedBytes)")
        log.notice("probe finished: \(drift <= 2 ? "AVFoundation path usable" : "export duration drift is too large")")
        // A completed probe does not run again on this install; a failure retries at the next launch.
        UserDefaults.standard.set(Date(), forKey: "downloadProbe.completedAt")
    }

    private static func seconds(_ value: Double) -> String {
        String(format: "%.2f", value)
    }

    /// A downloaded asset is a package directory, so both files and bundles are measured.
    private static func byteCount(_ url: URL) -> Int64 {
        guard let enumerator = FileManager.default.enumerator(
            at: url,
            includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey]
        ) else {
            let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0
            return size
        }
        var total: Int64 = 0
        for case let item as URL in enumerator {
            let values = try? item.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
            if values?.isRegularFile == true {
                total += Int64(values?.fileSize ?? 0)
            }
        }
        return total
    }
}

/// One `AVAssetDownloadTask`, bridged to `async` with a timeout.
@available(iOS 17.0, *)
private final class AssetDownloadProbe: NSObject, AVAssetDownloadDelegate {
    private let log: AppLog
    private let delegateQueue: OperationQueue = {
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        return queue
    }()
    private var continuation: CheckedContinuation<URL, Error>?
    private var session: AVAssetDownloadURLSession?
    private var task: AVAssetDownloadTask?
    private var packageURL: URL?
    private var lastPercent = -1
    private let started = Date()

    init(log: AppLog) {
        self.log = log
    }

    func download(_ manifest: URL) async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            self.continuation = continuation
            // AVAssetDownloadURLSession only accepts a background configuration.
            let configuration = URLSessionConfiguration.background(withIdentifier: "com.leshko.freetube.download-probe")
            configuration.isDiscretionary = false
            configuration.sessionSendsLaunchEvents = false
            let session = AVAssetDownloadURLSession(
                configuration: configuration,
                assetDownloadDelegate: self,
                delegateQueue: delegateQueue
            )
            self.session = session
            let asset = AVURLAsset(url: manifest)
            guard let task = session.makeAssetDownloadTask(
                asset: asset,
                assetTitle: "probe",
                assetArtworkData: nil,
                options: [:]
            ) else {
                self.resume(.failure(ProbeError.taskCreationFailed))
                return
            }
            self.task = task
            task.resume()
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(240))
                guard let self, self.continuation != nil else { return }
                self.task?.cancel()
                self.resume(.failure(ProbeError.timedOut))
            }
        }
    }

    func urlSession(
        _ session: URLSession,
        assetDownloadTask: AVAssetDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        // The location is only valid inside this callback; move the package out before returning.
        let target = FileManager.default.temporaryDirectory
            .appendingPathComponent("probe-package-\(UUID().uuidString).movpkg")
        do {
            try? FileManager.default.removeItem(at: target)
            try FileManager.default.moveItem(at: location, to: target)
            packageURL = target
        } catch {
            packageURL = nil
            log.error("probe: could not keep the downloaded package: \(error, privacy: .public)")
        }
    }

    func urlSession(
        _ session: URLSession,
        assetDownloadTask: AVAssetDownloadTask,
        didLoad timeRange: CMTimeRange,
        totalTimeRangesLoaded loadedTimeRanges: [NSValue],
        timeRangeExpectedToLoad: CMTimeRange
    ) {
        var loaded = 0.0
        for value in loadedTimeRanges { loaded += value.timeRangeValue.duration.seconds }
        let total = timeRangeExpectedToLoad.duration.seconds
        guard total > 0 else { return }
        let percent = Int(loaded / total * 10) * 10
        guard percent != lastPercent else { return }
        lastPercent = percent
        log.info("probe progress \(percent)% after \(String(format: "%.1f", Date().timeIntervalSince(started)))s")
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error {
            resume(.failure(error))
        } else if let packageURL {
            resume(.success(packageURL))
        } else {
            resume(.failure(ProbeError.missingPackage))
        }
    }

    private func resume(_ result: Result<URL, Error>) {
        let pending = continuation
        continuation = nil
        pending?.resume(with: result)
    }

    private enum ProbeError: LocalizedError {
        case taskCreationFailed
        case timedOut
        case missingPackage

        var errorDescription: String? {
            switch self {
            case .taskCreationFailed: return "AVAssetDownloadTask could not be created."
            case .timedOut: return "AVAssetDownloadTask timed out."
            case .missingPackage: return "AVAssetDownloadTask finished without a package."
            }
        }
    }
}
