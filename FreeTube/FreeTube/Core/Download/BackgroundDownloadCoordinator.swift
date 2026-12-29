import BackgroundTasks
import Foundation
import OSLog
import UIKit

/// Retains explicit download requests across suspension or termination so a background wake can
/// resume them. The queue stores only metadata and quality; in-flight ranges live in the system
/// background URL session, and each attempt resolves fresh URLs through DownloadManager.
@available(iOS 17.0, *)
@MainActor
final class BackgroundDownloadCoordinator {
    static let shared = BackgroundDownloadCoordinator()
    static let bgTaskIdentifier = "com.leshko.freetube.resume-downloads"

    private static let queueURL = AppDirectories.documents.deletingLastPathComponent()
        .appendingPathComponent("Library/Application Support/BackgroundDownloads.json")
    private let log = AppLog(subsystem: "com.leshko.freetube", category: "BGDownloads")
    private var pending: [BackgroundDownloadRequest]
    private var resumeTask: Task<Void, Never>?
    private var isRegistered = false
    private var hasScheduledRequest = false
    private var backgroundExecutionID: UIBackgroundTaskIdentifier = .invalid

    private init() {
        let data = try? Data(contentsOf: Self.queueURL)
        pending = data.flatMap { try? JSONDecoder().decode([BackgroundDownloadRequest].self, from: $0) } ?? []
        NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            BackgroundTransferService.shared.updateAppActive(false)
            Task { @MainActor [weak self] in self?.refreshBackgroundRuntime() }
        }
        NotificationCenter.default.addObserver(
            forName: UIApplication.willEnterForegroundNotification,
            object: nil,
            queue: .main
        ) { _ in
            BackgroundTransferService.shared.updateAppActive(true)
        }
        NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { _ in
            BackgroundTransferService.shared.updateAppActive(true)
        }
    }

    func ensureBackgroundRuntime() {
        guard !pending.isEmpty, backgroundExecutionID == .invalid else { return }
        startBackgroundRuntime()
    }

    func refreshBackgroundRuntime() {
        guard !pending.isEmpty else { return }
        endBackgroundRuntime()
        startBackgroundRuntime()
    }

    private func startBackgroundRuntime() {
        guard backgroundExecutionID == .invalid else { return }
        backgroundExecutionID = UIApplication.shared.beginBackgroundTask(withName: "FreeTubeDownloads") { [weak self] in
            BackgroundTransferService.shared.handOffForegroundTransfersToBackground()
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.endBackgroundRuntime()
                self.log.notice("Finite background runtime expired; system transfer continues")
                self.scheduleNextBackgroundTask()
            }
        }
        if backgroundExecutionID == .invalid {
            log.notice("Finite background runtime unavailable; handing off transfers")
            BackgroundTransferService.shared.handOffForegroundTransfersToBackground()
        } else {
            log.info("Requested finite background runtime for \(self.pending.count, privacy: .public) downloads")
        }
    }

    private func endBackgroundRuntime() {
        guard backgroundExecutionID != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundExecutionID)
        backgroundExecutionID = .invalid
    }

    func registerBackgroundTasks() {
        guard !isRegistered else { return }
        isRegistered = BGTaskScheduler.shared.register(
            forTaskWithIdentifier: Self.bgTaskIdentifier,
            using: .main
        ) { [weak self] task in
            guard let processingTask = task as? BGProcessingTask else {
                task.setTaskCompleted(success: false)
                return
            }
            Task { @MainActor [weak self] in
                guard let self else {
                    processingTask.setTaskCompleted(success: false)
                    return
                }
                self.handle(processingTask)
            }
        }
        if !isRegistered {
            log.error("Background processing task registration failed")
        } else if !pending.isEmpty {
            scheduleNextBackgroundTask()
        }
    }

    func record(video: Video, quality: VideoQuality) {
        guard !pending.contains(where: { $0.video.id == video.id }) else { return }
        pending.append(BackgroundDownloadRequest(video: video, quality: quality))
        save()
        scheduleNextBackgroundTask()
        ensureBackgroundRuntime()
    }

    func complete(videoID: String) {
        guard pending.contains(where: { $0.video.id == videoID }) else { return }
        pending.removeAll { $0.video.id == videoID }
        save()
        if pending.isEmpty {
            if hasScheduledRequest {
                BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Self.bgTaskIdentifier)
                hasScheduledRequest = false
            }
            endBackgroundRuntime()
        }
    }

    func hasPendingRequest(for videoID: String) -> Bool {
        pending.contains { $0.video.id == videoID }
    }

    /// Continue interrupted requests on a normal launch too. A running download is coalesced by
    /// DownloadManager, so this does not start a duplicate transfer.
    func resumePending() {
        ensureBackgroundRuntime()
        guard resumeTask == nil, !pending.isEmpty else { return }
        resumeTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                self.resumeTask = nil
            }
            while !Task.isCancelled, let request = self.pending.first {
                do {
                    _ = try await DownloadManager.shared.ensureDownloaded(
                        video: request.video,
                        quality: request.quality
                    )
                } catch is CancellationError {
                    // A user cancellation removes the request; continue with the next one.
                    // An expired background attempt remains queued for a later launch.
                    if Task.isCancelled || self.pending.contains(where: { $0.video.id == request.video.id }) {
                        break
                    }
                } catch {
                    // DownloadManager retains the failed row for manual retry. Do not loop a
                    // permanently refused video in every background task.
                    self.complete(videoID: request.video.id)
                    self.log.notice("Pending download failed for \(request.video.id, privacy: .public): \(String(describing: error), privacy: .public)")
                }
            }
        }
    }

    private func save() {
        if pending.isEmpty {
            try? FileManager.default.removeItem(at: Self.queueURL)
            return
        }
        do {
            try FileManager.default.createDirectory(
                at: Self.queueURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            let data = try JSONEncoder().encode(pending)
            try data.write(to: Self.queueURL, options: .atomic)
        } catch {
            log.error("Could not save pending download requests: \(String(describing: error), privacy: .public)")
        }
    }

    private func scheduleNextBackgroundTask() {
        guard isRegistered, !pending.isEmpty, !hasScheduledRequest else { return }
        let request = BGProcessingTaskRequest(identifier: Self.bgTaskIdentifier)
        request.requiresNetworkConnectivity = true
        request.requiresExternalPower = false
        do {
            try BGTaskScheduler.shared.submit(request)
            hasScheduledRequest = true
        } catch {
            log.notice("Could not schedule pending downloads: \(String(describing: error), privacy: .public)")
        }
    }

    private func handle(_ task: BGProcessingTask) {
        hasScheduledRequest = false
        log.info("Background download processing started with \(self.pending.count, privacy: .public) pending requests")
        resumePending()
        let currentRun = resumeTask
        // The request stays queued, so an unfinished download resumes on the next launch.
        task.expirationHandler = { [weak self] in
            Task { @MainActor [weak self] in
                self?.log.notice("Background processing expired; pending downloads resume on the next launch")
            }
        }
        Task { @MainActor [weak self] in
            await currentRun?.value
            guard let self else {
                task.setTaskCompleted(success: false)
                return
            }
            let finished = self.pending.isEmpty
            self.log.info("Background download processing ended; complete=\(finished, privacy: .public) pending=\(self.pending.count, privacy: .public)")
            task.setTaskCompleted(success: finished)
            if !finished { self.scheduleNextBackgroundTask() }
        }
    }
}
