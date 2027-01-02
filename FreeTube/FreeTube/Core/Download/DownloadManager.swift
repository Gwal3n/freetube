import Foundation
import OSLog
import SwiftData

/// Explicit downloads, local cache lookup, and observable transfer progress.
@available(iOS 17.0, *)
@Observable
@MainActor
final class DownloadManager {
    static let shared = DownloadManager()

    private(set) var activeTasks: [DownloadTaskSnapshot] = []
    private(set) var progressByVideoID: [String: Double] = [:]
    private(set) var phaseByVideoID: [String: String] = [:]

    @ObservationIgnored private let taskRegistry = DownloadTaskRegistry()

    private var inflight: [String: Task<URL, Error>] = [:]
    @ObservationIgnored private let mediaFinalizer = DownloadMediaFinalizer()
    @ObservationIgnored private let metadataWriter = DownloadMetadataWriter()
    @ObservationIgnored private let sourceSelector = DownloadSourceSelector()
    private let preferences = UserPreferences()
    @ObservationIgnored private let log = AppLog(subsystem: "com.leshko.freetube", category: "DownloadManager")
    @ObservationIgnored private let networkGate: DownloadNetworkGate

    private init() {
        networkGate = DownloadNetworkGate()
    }

    // MARK: - Public surface

    func localFile(for videoID: String) -> URL? {
        let url = Self.fileURL(for: videoID)
        guard FileManager.default.fileExists(atPath: url.path),
              let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attributes[.size] as? NSNumber,
              size.int64Value >= DownloadMediaFinalizer.minimumFileSize else {
            return nil
        }
        return url
    }

    func ensureDownloaded(video: Video, quality: VideoQuality) async throws -> URL {
        try Task.checkCancellation()
        log.info("ensureDownloaded(\(video.id, privacy: .public)) — title=\"\(video.title, privacy: .public)\" quality=\(quality.rawValue, privacy: .public)")
        // Join a running transfer before the size check, or a partial file reads as a cache hit.
        if let inflightTask = inflight[video.id] {
            if inflightTask.isCancelled {
                _ = try? await inflightTask.value
            } else {
                log.info("ensureDownloaded(\(video.id, privacy: .public)): joining inflight task")
                return try await inflightTask.value
            }
        }
        if let existing = localFile(for: video.id) {
            if BackgroundDownloadCoordinator.shared.hasPendingRequest(for: video.id) {
                // A killed process can leave a file large enough to pass the size check.
                do {
                    try await mediaFinalizer.validateFile(at: existing, quality: quality, videoID: video.id)
                    try Task.checkCancellation()
                    if DownloadsStore.shared.metadata(at: existing) == nil {
                        await metadataWriter.persist(video: video, fileURL: existing)
                    }
                    BackgroundDownloadCoordinator.shared.complete(videoID: video.id)
                    return existing
                } catch {
                    if Task.isCancelled { throw CancellationError() }
                    try? FileManager.default.removeItem(at: existing)
                }
            } else {
                log.info("ensureDownloaded(\(video.id, privacy: .public)): cache hit")
                Task { await OfflineCaptionStore.shared.downloadAvailableTracks(for: video.id) }
                return existing
            }
        }

        BackgroundDownloadCoordinator.shared.record(video: video, quality: quality)
        if taskRegistry.discardFailures(for: video.id) { publishSnapshots() }

        log.info("ensureDownloaded(\(video.id, privacy: .public)): checking network gate (allowCellular=\(self.preferences.allowCellularDownloads, privacy: .public))")
        do {
            try networkGate.requireAllowedNetwork(allowCellularDownloads: preferences.allowCellularDownloads)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            BackgroundDownloadCoordinator.shared.complete(videoID: video.id)
            let snapshotID = UUID().uuidString
            taskRegistry.rememberRetry(id: snapshotID, video: video, quality: quality)
            publish(snapshot: DownloadTaskSnapshot(
                id: snapshotID,
                videoID: video.id,
                title: video.title,
                state: .failed(error.localizedDescription),
                createdAt: .now
            ))
            throw error
        }
        try Task.checkCancellation()
        log.info("ensureDownloaded(\(video.id, privacy: .public)): network gate passed, spawning download task")

        let task = Task<URL, Error> { @MainActor [weak self] in
            guard let self else {
                throw YouTubeServiceError.unknown(NSError(domain: "DownloadManager", code: -1))
            }
            defer {
                self.inflight[video.id] = nil
            }
            do {
                let url = try await self.runDownload(video: video, quality: quality)
                BackgroundDownloadCoordinator.shared.complete(videoID: video.id)
                return url
            } catch {
                if Task.isCancelled {
                    log.info("download[\(video.id, privacy: .public)] stopped: cancelled")
                } else {
                    BackgroundDownloadCoordinator.shared.complete(videoID: video.id)
                }
                throw error
            }
        }
        inflight[video.id] = task
        return try await task.value
    }

    func deleteDownloaded(videoID: String, context: ModelContext) {
        let url = Self.fileURL(for: videoID)
        DownloadsStore.shared.delete(at: url)
        log.info("Deleted download \(videoID, privacy: .public)")
    }

    func cancel(taskID: String) {
        guard let snapshot = taskRegistry.cancel(taskID) else { return }
        log.info("download[\(snapshot.videoID, privacy: .public)] cancelled by user")
        BackgroundDownloadCoordinator.shared.complete(videoID: snapshot.videoID)
        progressByVideoID[snapshot.videoID] = nil
        phaseByVideoID[snapshot.videoID] = nil
        publishSnapshots()
        if let task = inflight[snapshot.videoID] {
            task.cancel()
        }
    }

    func cancel(videoID: String) {
        BackgroundDownloadCoordinator.shared.complete(videoID: videoID)
        let runningIDs = taskRegistry.activeTaskIDs(for: videoID)
        if runningIDs.isEmpty {
            log.info("download[\(videoID, privacy: .public)] cancelled by user before its first snapshot")
        }
        for id in runningIDs { cancel(taskID: id) }
        inflight[videoID]?.cancel()
    }

    func retry(taskID: String) async throws {
        guard let retry = taskRegistry.retryableRequest(for: taskID) else {
            throw NSError(
                domain: "com.leshko.freetube.download",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "This download can no longer be retried. Start it again from the video."]
            )
        }
        let snapshot = retry.snapshot
        let request = retry.request

        if let previous = inflight[snapshot.videoID] {
            _ = try? await previous.value
        }
        taskRegistry.remove(taskID)
        publishSnapshots()
        do {
            _ = try await ensureDownloaded(
                video: request.video,
                quality: request.quality
            )
        } catch {
            if !taskRegistry.hasSnapshot(for: snapshot.videoID) {
                taskRegistry.restoreRetry(snapshot: snapshot, request: request)
                publishSnapshots()
            }
            throw error
        }
    }

    // MARK: - Download execution

    private func runDownload(video: Video, quality: VideoQuality) async throws -> URL {
        let startedAt = Date()
        log.info("download[\(video.id, privacy: .public)] start quality=\(quality.rawValue, privacy: .public)")
        let snapshotID = UUID().uuidString
        taskRegistry.rememberRetry(id: snapshotID, video: video, quality: quality)
        log.debug("download[\(video.id, privacy: .public)] snapshotID=\(snapshotID, privacy: .public) → state=queued")
        publish(snapshot: DownloadTaskSnapshot(
            id: snapshotID,
            videoID: video.id,
            title: video.title,
            state: .queued,
            createdAt: .now
        ))

        let destination = Self.fileURL(for: video.id)
        let downloadsDir = destination.deletingLastPathComponent()
        log.debug("download[\(video.id, privacy: .public)] destination=\(destination.path, privacy: .public)")

        // Directory setup stays off the main actor. Completed temporary tracks are kept so a
        // relaunch can reuse them instead of downloading the whole video again.
        await Task.detached(priority: .utility) {
            try? FileManager.default.createDirectory(at: downloadsDir, withIntermediateDirectories: true)
        }.value

        if try await tryNativeDownload(
            video: video,
            quality: quality,
            destination: destination,
            snapshotID: snapshotID,
            startedAt: startedAt
        ) {
            return destination
        }

        do {
            log.info("download[\(video.id, privacy: .public)] source=youtubekit")
            try await runYouTubeKitFallback(
                video: video,
                quality: quality,
                destination: destination,
                snapshotID: snapshotID
            )
            try Task.checkCancellation()
            try await mediaFinalizer.validateFile(at: destination, quality: quality, videoID: video.id)
            try Task.checkCancellation()
            await metadataWriter.persist(video: video, fileURL: destination)
            publish(snapshot: DownloadTaskSnapshot(
                id: snapshotID, videoID: video.id, title: video.title,
                state: .completed(destination), createdAt: .now
            ))
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                self.taskRegistry.remove(snapshotID)
                self.publishSnapshots()
            }
            log.info("download[\(video.id, privacy: .public)] source=youtubekit success in \(String(format: "%.1f", Date().timeIntervalSince(startedAt)), privacy: .public)s")
            return destination
        } catch is CancellationError {
            try? FileManager.default.removeItem(at: destination)
            throw CancellationError()
        } catch {
            try? FileManager.default.removeItem(at: destination)
            if Task.isCancelled { throw CancellationError() }
            log.error("download[\(video.id, privacy: .public)] source=youtubekit failed: \(String(describing: error), privacy: .public)")
            let failure = DownloadFailure.wrapping(error)
            publish(snapshot: DownloadTaskSnapshot(
                id: snapshotID, videoID: video.id, title: video.title,
                state: .failed(failure.localizedDescription), createdAt: .now
            ))
            throw failure
        }
    }

    /// False on a non-cancellation failure, so the direct-format fallback can run.
    private func tryNativeDownload(
        video: Video,
        quality: VideoQuality,
        destination: URL,
        snapshotID: String,
        startedAt: Date
    ) async throws -> Bool {
        do {
            log.info("native-download[\(video.id, privacy: .public)] resolving playback source")
            phaseByVideoID[video.id] = "stream"
            publish(snapshot: DownloadTaskSnapshot(
                id: snapshotID, videoID: video.id, title: video.title,
                state: .preparing, createdAt: .now
            ))
            let resolved = try await sourceSelector.nativeSource(video: video, quality: quality)
            try Task.checkCancellation()
            try await downloadResolvedSource(
                resolved,
                to: destination,
                audioOnly: quality == .audioOnly,
                quality: quality,
                video: video,
                snapshotID: snapshotID
            )
            try Task.checkCancellation()
            try await mediaFinalizer.validateFile(at: destination, quality: quality, videoID: video.id)
            await metadataWriter.persist(video: video, fileURL: destination)
            publish(snapshot: DownloadTaskSnapshot(
                id: snapshotID, videoID: video.id, title: video.title,
                state: .completed(destination), createdAt: .now
            ))
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                self.taskRegistry.remove(snapshotID)
                self.publishSnapshots()
            }
            log.info("download[\(video.id, privacy: .public)] source=native success in \(String(format: "%.1f", Date().timeIntervalSince(startedAt)), privacy: .public)s")
            return true
        } catch is CancellationError {
            try? FileManager.default.removeItem(at: destination)
            throw CancellationError()
        } catch {
            try? FileManager.default.removeItem(at: destination)
            if Task.isCancelled { throw CancellationError() }
            // The streams are on disk; a failed mux is reported rather than re-downloaded.
            if phaseByVideoID[video.id] == "muxing" {
                log.error("native-download[\(video.id, privacy: .public)] mux failed: \(String(describing: error), privacy: .public)")
                throw DownloadFailure.wrapping(error)
            }
            let failure = DownloadFailure.wrapping(error)
            if failure == .forbidden || failure == .incompleteTransfer {
                log.notice("native-download[\(video.id, privacy: .public)] transfer failed (\(String(describing: failure), privacy: .public)); invalidating signed URLs and resolving once more")
                await StreamURLCache.shared.remove(videoID: video.id, formatID: "native-\(quality.rawValue)")
                await StreamURLCache.shared.remove(videoID: video.id, formatID: "native-paired-\(quality.rawValue)")
                await StreamURLCache.shared.remove(videoID: video.id, formatID: "native-progressive-\(quality.rawValue)")
                await StreamURLCache.shared.remove(videoID: video.id, formatID: NativeStreamService.downloadCacheKey(for: quality))
                do {
                    let refreshed = try await sourceSelector.nativeSource(video: video, quality: quality)
                    try await downloadResolvedSource(
                        refreshed,
                        to: destination,
                        audioOnly: quality == .audioOnly,
                        quality: quality,
                        video: video,
                        snapshotID: snapshotID
                    )
                    try await mediaFinalizer.validateFile(at: destination, quality: quality, videoID: video.id)
                    await metadataWriter.persist(video: video, fileURL: destination)
                    publish(snapshot: DownloadTaskSnapshot(
                        id: snapshotID, videoID: video.id, title: video.title,
                        state: .completed(destination), createdAt: .now
                    ))
                    Task { @MainActor in
                        try? await Task.sleep(nanoseconds: 2_000_000_000)
                        self.taskRegistry.remove(snapshotID)
                        self.publishSnapshots()
                    }
                    log.info("download[\(video.id, privacy: .public)] source=native success after fresh resolution")
                    return true
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    try? FileManager.default.removeItem(at: destination)
                    log.notice("native-download[\(video.id, privacy: .public)] fresh-resolution retry failed: \(String(describing: error), privacy: .public)")
                }
            }
            try Task.checkCancellation()
            log.notice("native-download[\(video.id, privacy: .public)] failed: \(String(describing: error), privacy: .public); trying YouTubeKit")
        }
        return false
    }

    private func handleProgress(
        status: String,
        downloaded: Int,
        total: Int,
        bytesPerSecond: Double,
        secondsRemaining: Double?,
        phase: String,
        snapshotID: String,
        videoID: String,
        videoTitle: String
    ) {
        guard !taskRegistry.isCancelled(snapshotID) else { return }
        let progress = total > 0 ? max(0, min(1, Double(downloaded) / Double(total))) : 0

        if status == "downloading" {
            guard taskRegistry.shouldPublishProgress(for: videoID) else { return }

            let speed = bytesPerSecond >= 1
                ? String(format: "%.2f MB/s", bytesPerSecond / 1_048_576)
                : "–"
            let eta = secondsRemaining.map(PlaybackTime.length) ?? "–"
            log.debug("download[\(videoID, privacy: .public)] \(phase, privacy: .public) progress: \(String(format: "%.1f", progress * 100), privacy: .public)% (\(downloaded / 1_024, privacy: .public)/\(total / 1_024, privacy: .public) KiB) speed=\(speed, privacy: .public) eta=\(eta, privacy: .public)")
            if phaseByVideoID[videoID] != phase {
                phaseByVideoID[videoID] = phase
            }
            publish(snapshot: DownloadTaskSnapshot(
                id: snapshotID,
                videoID: videoID,
                title: videoTitle,
                state: .downloading(progress: progress),
                createdAt: .now
            ))
        } else if status == "finished" {
            log.info("download[\(videoID, privacy: .public)] \(phase, privacy: .public) finished — moving to next phase")
            taskRegistry.resetProgressThrottle(for: videoID)
        } else if status == "error" {
            log.error("download[\(videoID, privacy: .public)] progress hook reports error")
            taskRegistry.resetProgressThrottle(for: videoID)
        } else {
            log.debug("download[\(videoID, privacy: .public)] progress hook status=\(status, privacy: .public)")
        }
    }

    // MARK: - YouTubeKit / TVHTML5 fallback

    private func runYouTubeKitFallback(video: Video, quality: VideoQuality, destination: URL, snapshotID: String) async throws {
        log.info("youtube-kit-download[\(video.id, privacy: .public)] fetching stream info")
        publish(snapshot: DownloadTaskSnapshot(
            id: snapshotID, videoID: video.id, title: video.title,
            state: .preparing, createdAt: .now
        ))
        phaseByVideoID[video.id] = "stream"

        guard let source = await sourceSelector.fallbackSource(videoID: video.id) else {
            throw DownloadFailure.noFormats
        }
        let formats = source.formats
        let client = source.client
        log.info("youtube-kit-download[\(video.id, privacy: .public)] \(formats.count, privacy: .public) usable formats client=\(String(describing: client), privacy: .public)")
        let maxHeight = DownloadFormatPolicy.targetHeight(for: quality)

        try? FileManager.default.removeItem(at: destination)

        if quality == .audioOnly {
            guard let audioFormat = DownloadFormatPolicy.pickBestAudioOnly(formats: formats),
                  let audioURL = audioFormat.url,
                  audioFormat.mimeType.lowercased().contains("mp4") || audioFormat.mimeType.lowercased().contains("m4a") else {
                throw DownloadFailure.noFormats
            }
            let audioFile = destination.deletingPathExtension().appendingPathExtension("fallback.audio.m4a")
            defer { try? FileManager.default.removeItem(at: audioFile) }
            phaseByVideoID[video.id] = "audio"
            try await downloadStream(
                from: audioURL, to: audioFile, videoID: video.id,
                snapshotID: snapshotID, title: video.title,
                client: client
            )
            try Task.checkCancellation()
            phaseByVideoID[video.id] = "muxing"
            try await remuxAudio(audioFile, to: destination)
            try Task.checkCancellation()
            return
        }

        // Progressive single-file first (itag 18); otherwise adaptive A/V + remux.
        if let progressive = DownloadFormatPolicy.pickBestProgressive(formats: formats, maxHeight: maxHeight),
           let url = progressive.url {
            log.info("youtube-kit-download[\(video.id, privacy: .public)] progressive height=\(progressive.height ?? 0, privacy: .public)")
            try await downloadStream(
                from: url, to: destination, videoID: video.id,
                snapshotID: snapshotID, title: video.title, client: client
            )
            return
        }

        let videoFormat = DownloadFormatPolicy.pickBestVideoOnly(formats: formats, maxHeight: maxHeight)
        let audioFormat = DownloadFormatPolicy.pickBestAudioOnly(formats: formats)
        guard let videoFormat, let videoURL = videoFormat.url,
              let audioFormat, let audioURL = audioFormat.url else {
            log.error("youtube-kit-download[\(video.id, privacy: .public)] no suitable formats found")
            throw DownloadFailure.noFormats
        }

        let downloadsDir = destination.deletingLastPathComponent()
        let stem = destination.deletingPathExtension().lastPathComponent
        let videoFile = downloadsDir.appendingPathComponent("\(stem).fallback.video.mp4")
        let audioFile = downloadsDir.appendingPathComponent("\(stem).fallback.audio.m4a")
        defer {
            try? FileManager.default.removeItem(at: videoFile)
            try? FileManager.default.removeItem(at: audioFile)
        }

        log.info("youtube-kit-download[\(video.id, privacy: .public)] adaptive video height=\(videoFormat.height ?? 0, privacy: .public)")
        phaseByVideoID[video.id] = "video"
        try await downloadFallbackMedia(
            from: videoURL, to: videoFile, videoID: video.id,
            snapshotID: snapshotID, title: video.title, client: client,
            alternateURLs: DownloadFormatPolicy.alternateVideoOnlyURLs(
                formats: formats, maxHeight: maxHeight, excluding: videoURL
            )
        )
        phaseByVideoID[video.id] = "audio"
        try await downloadFallbackMedia(
            from: audioURL, to: audioFile, videoID: video.id,
            snapshotID: snapshotID, title: video.title, client: client,
            alternateURLs: DownloadFormatPolicy.alternateAudioOnlyURLs(
                formats: formats, excluding: audioURL
            )
        )
        phaseByVideoID[video.id] = "muxing"

        try await mediaFinalizer.mux(
            video: videoFile, audio: audioFile, destination: destination
        )
    }

    private func remuxAudio(_ source: URL, to destination: URL) async throws {
        guard await MediaMuxer.audioOnly(source, into: destination) else {
            throw DownloadFailure.remuxFailed
        }
    }

    private func downloadStream(
        from url: URL,
        to destination: URL,
        videoID: String,
        snapshotID: String,
        title: String,
        client: DownloadClientIdentity? = nil,
        sourceLabel: String = "fallback",
        progressBase: Int64 = 0,
        progressTotal: Int64? = nil
    ) async throws {
        let reportProgress: @Sendable (DownloadTransferProgress) -> Void = { [weak self] transfer in
            Task { @MainActor [weak self] in
                guard let self,
                      let snapshot = self.taskRegistry.snapshot(for: snapshotID) else { return }
                switch snapshot.state {
                case .preparing, .downloading: break
                case .queued, .paused, .completed, .failed: return
                }
                self.handleProgress(
                    status: "downloading",
                    downloaded: Int(clamping: progressBase + transfer.delivered),
                    total: Int(clamping: progressTotal ?? transfer.total),
                    bytesPerSecond: transfer.bytesPerSecond,
                    secondsRemaining: transfer.secondsRemaining,
                    phase: self.phaseByVideoID[videoID] ?? "stream",
                    snapshotID: snapshotID,
                    videoID: videoID,
                    videoTitle: title
                )
            }
        }
        try await MediaStreamDownloader.download(
            url,
            to: destination,
            client: client,
            label: sourceLabel,
            onProgress: reportProgress
        )
        guard let size = try? FileManager.default.attributesOfItem(atPath: destination.path)[.size] as? NSNumber,
              size.int64Value >= DownloadMediaFinalizer.minimumFileSize else {
            log.error("[\(sourceLabel, privacy: .public)] refusing undersized stream")
            try? FileManager.default.removeItem(at: destination)
            throw DownloadFailure.incompleteTransfer
        }
    }

    /// AVFoundation cancels exports when an app loses background runtime. The completed source
    /// tracks stay intact, so retry the merge once the app can run it in the foreground.
    private func muxWithForegroundRetry(
        video: URL,
        audio: URL,
        destination: URL,
        videoID: String
    ) async throws {
        let maxAttempts = 3
        var lastError: NSError?
        for attempt in 1...maxAttempts {
            try await waitForForegroundForMux()
            try Task.checkCancellation()
            do {
                try await mediaFinalizer.mux(video: video, audio: audio, destination: destination)
                return
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                let nsError = error as NSError
                guard Self.isInterruptedMux(error) else {
                    log.error("download[\(videoID, privacy: .public)] mux failed: \(nsError.domain, privacy: .public)/\(nsError.code, privacy: .public)")
                    throw DownloadFailure.remuxFailed
                }
                lastError = nsError
                guard attempt < maxAttempts else { break }
                log.notice("download[\(videoID, privacy: .public)] mux interrupted (\(nsError.domain, privacy: .public)/\(nsError.code, privacy: .public)); retrying when foreground attempt \(attempt + 1, privacy: .public)/\(maxAttempts, privacy: .public)")
            }
        }
        let reason = lastError.map { "\($0.domain)/\($0.code)" } ?? "unknown"
        log.error("download[\(videoID, privacy: .public)] mux failed after retries: \(reason, privacy: .public)")
        throw DownloadFailure.remuxFailed
    }

    private func waitForForegroundForMux() async throws {
        guard !BackgroundTransferService.shared.isAppActive else { return }
        log.info("Mux waiting for foreground")
        while !BackgroundTransferService.shared.isAppActive {
            try await Task.sleep(for: .milliseconds(500))
            try Task.checkCancellation()
        }
    }

    private static func isInterruptedMux(_ error: Error) -> Bool {
        if error is MediaMuxer.Interrupted { return true }
        let nsError = error as NSError
        return nsError.domain == "AVFoundationErrorDomain" && nsError.code == -11847
    }

    /// Retries on CDN 403 with the next alternate itag.
    private func downloadFallbackMedia(
        from url: URL,
        to destination: URL,
        videoID: String,
        snapshotID: String,
        title: String,
        client: DownloadClientIdentity,
        alternateURLs: [URL]
    ) async throws {
        var candidates = [url] + alternateURLs
        if candidates.count > 3 { candidates = Array(candidates.prefix(3)) }
        var lastError: Error = DownloadFailure.unavailable
        for (index, candidate) in candidates.enumerated() {
            do {
                try await downloadStream(
                    from: candidate, to: destination, videoID: videoID,
                    snapshotID: snapshotID, title: title, client: client
                )
                return
            } catch is CancellationError {
                throw CancellationError()
            } catch let failure as DownloadFailure where failure == .forbidden {
                lastError = failure
                log.notice("youtube-kit-download[\(videoID, privacy: .public)] CDN forbidden on attempt \(index + 1, privacy: .public)/\(candidates.count, privacy: .public); trying next format")
                continue
            } catch {
                throw error
            }
        }
        throw lastError
    }

    private func downloadResolvedSource(
        _ source: NativeStreamResult,
        to destination: URL,
        audioOnly: Bool,
        quality: VideoQuality,
        video: Video,
        snapshotID: String
    ) async throws {
        if source.mediaKind == .paired {
            guard let audioURL = source.audioURL else {
                throw DownloadFailure.noFormats
            }
            guard !audioOnly else { throw DownloadFailure.noFormats }
            let temporaryVideo = destination.deletingPathExtension().appendingPathExtension("native.video.mp4")
            let temporaryAudio = destination.deletingPathExtension().appendingPathExtension("native.audio.m4a")
            defer {
                try? FileManager.default.removeItem(at: temporaryVideo)
                try? FileManager.default.removeItem(at: temporaryAudio)
            }
            // Both lengths are known, so the bar follows bytes across both tracks.
            let videoBytes = declaredBytes(of: source.url)
            let audioBytes = declaredBytes(of: audioURL)
            let transferBytes: Int64? = if let videoBytes, let audioBytes { videoBytes + audioBytes } else { nil }
            phaseByVideoID[video.id] = "video"
            if let videoBytes, fileSize(at: temporaryVideo) == videoBytes {
                log.info("native-download[\(video.id, privacy: .public)] reusing completed video track")
            } else {
                try await downloadStream(
                    from: source.url, to: temporaryVideo, videoID: video.id,
                    snapshotID: snapshotID, title: video.title,
                    sourceLabel: "native-video",
                    progressTotal: transferBytes
                )
            }
            try Task.checkCancellation()
            phaseByVideoID[video.id] = "audio"
            if let audioBytes, fileSize(at: temporaryAudio) == audioBytes {
                log.info("native-download[\(video.id, privacy: .public)] reusing completed audio track")
            } else {
                try await downloadStream(
                    from: audioURL, to: temporaryAudio, videoID: video.id,
                    snapshotID: snapshotID, title: video.title,
                    sourceLabel: "native-audio",
                    progressBase: videoBytes ?? 0,
                    progressTotal: transferBytes
                )
            }
            try Task.checkCancellation()
            phaseByVideoID[video.id] = "muxing"
            try await muxWithForegroundRetry(
                video: temporaryVideo, audio: temporaryAudio, destination: destination, videoID: video.id
            )
            try Task.checkCancellation()
            return
        }

        if audioOnly, source.mediaKind == .direct {
            log.info("native-download[\(video.id, privacy: .public)] direct progressive audio transfer")
            phaseByVideoID[video.id] = "audio"
            let temporaryAudio = destination.deletingPathExtension().appendingPathExtension("audio.m4a")
            defer { try? FileManager.default.removeItem(at: temporaryAudio) }
            let audioBytes = declaredBytes(of: source.url)
            if let audioBytes, fileSize(at: temporaryAudio) == audioBytes {
                log.info("native-download[\(video.id, privacy: .public)] reusing completed audio track")
            } else {
                try await downloadStream(
                    from: source.url,
                    to: temporaryAudio,
                    videoID: video.id,
                    snapshotID: snapshotID,
                    title: video.title,
                    sourceLabel: "native-audio",
                    progressTotal: audioBytes
                )
            }
            try Task.checkCancellation()
            phaseByVideoID[video.id] = "muxing"
            publish(snapshot: DownloadTaskSnapshot(
                id: snapshotID, videoID: video.id, title: video.title,
                state: .downloading(progress: 0), createdAt: .now
            ))
            try await remuxAudio(temporaryAudio, to: destination)
            try Task.checkCancellation()
            return
        }

        if source.mediaKind == .direct {
            phaseByVideoID[video.id] = "stream"
            try await downloadStream(
                from: source.url, to: destination, videoID: video.id,
                snapshotID: snapshotID, title: video.title,
                sourceLabel: "native-video",
                progressTotal: declaredBytes(of: source.url)
            )
            return
        }

        throw DownloadFailure.noFormats
    }

    // MARK: - File locations + format selection

    static func fileURL(for videoID: String) -> URL {
        downloadsDirectory.appendingPathComponent("\(videoID).mp4")
    }

    private static let downloadsDirectory = AppDirectories.documents

    private func declaredBytes(of url: URL) -> Int64? {
        URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?.first { $0.name == "clen" }?.value.flatMap(Int64.init)
    }

    private func fileSize(at url: URL) -> Int64? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attributes[.size] as? NSNumber else { return nil }
        return size.int64Value
    }

    // MARK: - Snapshots

    private func publish(snapshot: DownloadTaskSnapshot) {
        guard let snapshot = taskRegistry.publish(
            snapshot,
            phase: phaseByVideoID[snapshot.videoID] ?? "stream"
        ) else { return }
        if case .downloading(let value) = snapshot.state {
            progressByVideoID[snapshot.videoID] = value
        } else if case .completed = snapshot.state {
            progressByVideoID.removeValue(forKey: snapshot.videoID)
        } else if case .failed = snapshot.state {
            progressByVideoID.removeValue(forKey: snapshot.videoID)
        }
        publishSnapshots()
    }

    private func publishSnapshots() {
        activeTasks = taskRegistry.snapshots
        log.debug("publishSnapshots: \(self.activeTasks.count, privacy: .public) entries")
    }
}

@available(iOS 17.0, *)
extension DownloadManager: DownloadManagerLike {}
