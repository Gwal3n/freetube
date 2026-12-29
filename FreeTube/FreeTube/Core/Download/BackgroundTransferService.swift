import Foundation
import OSLog
import UIKit

/// Durable ranged transfer over a background `URLSession`. Each 4 MB range is its own system
/// download task; completed ranges are staged on disk so a suspended or killed app resumes with
/// the bytes it already has. Signed media URLs live only in the in-flight system tasks.
@available(iOS 17.0, *)
nonisolated final class BackgroundTransferService: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    static let shared = BackgroundTransferService()
    private static let legacySessionIdentifier = "com.leshko.freetube.bg-transfers"
    /// A background session stays bound to the app container that created it. Reusing one fixed
    /// identifier across reinstalls or resigns leaves the daemon pointing at a stale container, and
    /// completed tasks then fail with `NSURLErrorCannotCreateFile` (-3000). Keying the identifier
    /// to the current container's UUID gives each container a fresh, matching session.
    static let sessionIdentifier: String = {
        let container = AppDirectories.documents.deletingLastPathComponent().lastPathComponent
        let suffix = String(container.filter { $0.isLetter || $0.isNumber || $0 == "-" }.prefix(64))
        return "\(legacySessionIdentifier).\(suffix.isEmpty ? "default" : suffix)"
    }()
    private static let blockSize: Int64 = 4 * 1_024 * 1_024

    private struct TaskInfo: Codable, Sendable {
        let transferID: String
        let blockIndex: Int
        let start: Int64
        let end: Int64
        let expectedLength: Int64
        let totalBytes: Int64
        let totalBlocks: Int
        let isWholeFile: Bool
    }

    private enum TaskOutcome: Sendable {
        case success(Int64)
        case failure(DownloadFailure)
    }

    private struct AssemblyJob: Sendable {
        let transferID: String
        let stagingDirectory: URL
        let destination: URL
        let totalBytes: Int64
        let totalBlocks: Int
        let isWholeFile: Bool
        let label: String
    }

    private final class Waiter: @unchecked Sendable {
        let transferID: String
        let destination: URL
        let stagingDirectory: URL
        let request: URLRequest
        let label: String
        let onProgress: @Sendable (DownloadTransferProgress) -> Void
        var continuation: CheckedContinuation<Void, Error>?
        var totalBytes: Int64
        var blockSize: Int64 = 0
        var totalBlocks: Int = 0
        var isWholeFile = false
        var completedBytes: Int64 = 0
        var remaining: Set<Int> = []
        var reservedBlocks: [Int: Int] = [:]
        var isPrepared = false
        var isFinishing = false
        var failed = false
        var blockRetries: [Int: Int] = [:]
        var dynamicTotalBytes: Int64 = 0
        var lastReportAt = Date.distantPast
        var samples: [(Date, Int64)] = []

        init(
            transferID: String,
            destination: URL,
            stagingDirectory: URL,
            request: URLRequest,
            label: String,
            totalBytes: Int64,
            onProgress: @escaping @Sendable (DownloadTransferProgress) -> Void
        ) {
            self.transferID = transferID
            self.destination = destination
            self.stagingDirectory = stagingDirectory
            self.request = request
            self.label = label
            self.totalBytes = totalBytes
            self.onProgress = onProgress
        }
    }

    private let lock = NSLock()
    private let log = AppLog(subsystem: "com.leshko.freetube", category: "BGTransfer")
    private var sessionInstance: URLSession?
    private var waiters: [String: Waiter] = [:]
    private var taskInfoByID: [Int: TaskInfo] = [:]
    private var partialBytesByTask: [Int: Int64] = [:]
    private var taskOutcomes: [Int: TaskOutcome] = [:]
    private var finishedTaskIDs: Set<Int> = []
    private var backgroundCompletionHandler: (() -> Void)?

    private override init() {
        super.init()
    }

    func start() {
        cleanUpLegacySessionIfNeeded()
        _ = session
    }

    private func cleanUpLegacySessionIfNeeded() {
        let key = "com.leshko.freetube.bgLegacySessionCleaned.\(Self.sessionIdentifier)"
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        UserDefaults.standard.set(true, forKey: key)
        let legacy = URLSession(
            configuration: .background(withIdentifier: Self.legacySessionIdentifier),
            delegate: nil,
            delegateQueue: nil
        )
        legacy.invalidateAndCancel()
        log.notice("Invalidated legacy background session")
    }

    private var session: URLSession {
        lock.lock()
        defer { lock.unlock() }
        if let sessionInstance { return sessionInstance }
        let configuration = URLSessionConfiguration.background(withIdentifier: Self.sessionIdentifier)
        configuration.sessionSendsLaunchEvents = true
        configuration.isDiscretionary = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 60 * 60 * 24
        configuration.httpMaximumConnectionsPerHost = 8
        let queue = OperationQueue()
        queue.name = "BackgroundTransferService"
        queue.maxConcurrentOperationCount = 1
        let created = URLSession(configuration: configuration, delegate: self, delegateQueue: queue)
        sessionInstance = created
        log.info("Background session ready id=\(Self.sessionIdentifier, privacy: .public)")
        return created
    }

    // MARK: - Background session events

    func handleEventsForBackgroundURLSession(completionHandler: @escaping () -> Void) {
        lock.lock()
        let previous = backgroundCompletionHandler
        backgroundCompletionHandler = completionHandler
        lock.unlock()
        previous?()
        start()
        Task { @MainActor in
            BackgroundDownloadCoordinator.shared.ensureBackgroundRuntime()
            BackgroundDownloadCoordinator.shared.resumePending()
            PlaylistDownloadCoordinator.shared.resumeInterruptedJobs()
        }
        log.info("Background URL session relaunched app")
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        lock.lock()
        let handler = backgroundCompletionHandler
        backgroundCompletionHandler = nil
        lock.unlock()
        guard let handler else { return }
        DispatchQueue.main.async { handler() }
    }

    // MARK: - Public transfer

    func download(
        request: URLRequest,
        to destination: URL,
        label: String,
        onProgress: @escaping @Sendable (DownloadTransferProgress) -> Void
    ) async throws {
        try Task.checkCancellation()
        let totalBytes = await Self.resolveTotalBytes(for: request)
        try Task.checkCancellation()
        let transferID = Self.transferID(for: destination, request: request, label: label, totalBytes: totalBytes)
        let staging = Self.stagingDirectory(for: transferID)
        let waiter = Waiter(
            transferID: transferID,
            destination: destination,
            stagingDirectory: staging,
            request: request,
            label: label,
            totalBytes: totalBytes,
            onProgress: onProgress
        )

        lock.lock()
        if waiters[transferID] != nil {
            lock.unlock()
            throw DownloadFailure.unavailable
        }
        waiters[transferID] = waiter
        lock.unlock()

        let startedAt = Date()
        do {
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                    lock.lock()
                    let active = waiters[transferID] === waiter
                    if active { waiter.continuation = continuation }
                    lock.unlock()
                    if active {
                        Task { await self.prepare(waiter) }
                    } else {
                        continuation.resume(throwing: CancellationError())
                    }
                }
            } onCancel: {
                self.cancel(transferID: transferID, deleteStaging: true)
            }
        } catch {
            if error is CancellationError {
                try? FileManager.default.removeItem(at: staging)
            }
            throw error
        }

        let bytes = Self.fileSize(destination) ?? 0
        let seconds = Date().timeIntervalSince(startedAt)
        let rate = seconds > 0 ? Double(bytes) / seconds / 1_048_576 : 0
        log.info("[\(label, privacy: .public)] background transfer wrote \(bytes, privacy: .public) bytes in \(String(format: "%.1f", seconds), privacy: .public)s (\(String(format: "%.2f", rate), privacy: .public) MB/s)")
    }

    // MARK: - Preparation + scheduling

    private func prepare(_ waiter: Waiter) async {
        do {
            try FileManager.default.createDirectory(at: waiter.stagingDirectory, withIntermediateDirectories: true)
            if let values = try? waiter.stagingDirectory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]),
               let capacity = values.volumeAvailableCapacityForImportantUsage {
                log.info("[\(waiter.label, privacy: .public)] free storage \(capacity, privacy: .public) bytes")
            }
            let totalBytes = waiter.totalBytes
            let blockSize = Self.blockSize
            let isWholeFile = totalBytes <= 0
            let totalBlocks = isWholeFile ? 1 : Int((totalBytes + blockSize - 1) / blockSize)

            let existingTasks = await allTasks()
            for task in existingTasks {
                guard let info = Self.decodeTaskInfo(task.taskDescription),
                      info.transferID == waiter.transferID else { continue }
                task.cancel()
            }

            var blocksToSchedule: [Int] = []
            var initialProgress: DownloadTransferProgress?
            lock.lock()
            guard waiters[waiter.transferID] === waiter, !waiter.failed else {
                lock.unlock()
                return
            }
            waiter.totalBytes = totalBytes
            waiter.blockSize = blockSize
            waiter.totalBlocks = totalBlocks
            waiter.isWholeFile = isWholeFile

            var completed: Int64 = 0
            var remaining = Set<Int>()
            for index in 0..<totalBlocks {
                let expected = Self.expectedLength(
                    index: index, totalBytes: totalBytes, blockSize: blockSize, isWholeFile: isWholeFile
                )
                let fileURL = Self.blockFileURL(waiter.stagingDirectory, index: index, isWholeFile: isWholeFile)
                if let size = Self.fileSize(fileURL), (isWholeFile ? size > 0 : size == expected) {
                    completed += isWholeFile ? size : expected
                } else {
                    remaining.insert(index)
                }
            }
            waiter.completedBytes = completed
            waiter.remaining = remaining
            waiter.samples = [(Date(), completed)]

            for (taskID, info) in taskInfoByID where info.transferID == waiter.transferID {
                taskInfoByID[taskID] = nil
                partialBytesByTask[taskID] = nil
            }
            blocksToSchedule = remaining.sorted()
            waiter.isPrepared = true
            let reusedBlocks = totalBlocks - remaining.count
            log.info("[\(waiter.label, privacy: .public)] prepared \(reusedBlocks, privacy: .public)/\(totalBlocks, privacy: .public) blocks, reusing \(completed, privacy: .public) bytes, scheduling \(blocksToSchedule.count, privacy: .public)")
            initialProgress = progressSnapshotLocked(waiter, force: true)
            lock.unlock()

            if let initialProgress { waiter.onProgress(initialProgress) }
            schedule(blocks: blocksToSchedule, for: waiter)
            finishIfReady(waiter.transferID)
        } catch {
            fail(waiter.transferID, error: DownloadFailure.wrapping(error))
        }
    }

    private func schedule(blocks: [Int], for waiter: Waiter) {
        for index in blocks {
            let start: Int64
            let end: Int64
            let expected: Int64
            if waiter.isWholeFile {
                start = 0
                end = 0
                expected = 0
            } else {
                start = Int64(index) * waiter.blockSize
                end = min(waiter.totalBytes, start + waiter.blockSize) - 1
                expected = end - start + 1
            }

            var request = waiter.request
            if !waiter.isWholeFile {
                request.setValue("bytes=\(start)-\(end)", forHTTPHeaderField: "Range")
                request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
            }
            let info = TaskInfo(
                transferID: waiter.transferID,
                blockIndex: index,
                start: start,
                end: end,
                expectedLength: expected,
                totalBytes: waiter.totalBytes,
                totalBlocks: waiter.totalBlocks,
                isWholeFile: waiter.isWholeFile
            )
            guard let description = Self.encodeTaskInfo(info) else {
                fail(waiter.transferID, error: DownloadFailure.unavailable)
                return
            }
            let task = session.downloadTask(with: request)
            task.taskDescription = description

            var shouldResume = false
            lock.lock()
            if waiters[waiter.transferID] === waiter,
               !waiter.failed,
               !waiter.isFinishing,
               waiter.remaining.contains(index),
               waiter.reservedBlocks[index] == nil {
                taskInfoByID[task.taskIdentifier] = info
                waiter.reservedBlocks[index] = task.taskIdentifier
                shouldResume = true
            }
            lock.unlock()

            if shouldResume {
                task.resume()
            } else {
                task.cancel()
            }
        }
    }

    // MARK: - URLSessionDownloadDelegate

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        let taskID = downloadTask.taskIdentifier
        var progress: DownloadTransferProgress?
        var callback: (@Sendable (DownloadTransferProgress) -> Void)?
        lock.lock()
        if let info = taskInfoByID[taskID] {
            partialBytesByTask[taskID] = totalBytesWritten
            if let waiter = waiters[info.transferID], !waiter.failed, !waiter.isFinishing {
                if totalBytesExpectedToWrite > 0 {
                    waiter.dynamicTotalBytes = max(waiter.dynamicTotalBytes, totalBytesExpectedToWrite)
                }
                progress = progressSnapshotLocked(waiter, force: false)
                callback = waiter.onProgress
            }
        }
        lock.unlock()
        if let progress { callback?(progress) }
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        let taskID = downloadTask.taskIdentifier
        guard let info = Self.decodeTaskInfo(downloadTask.taskDescription) else { return }
        let status = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? -1
        let size = Self.fileSize(location) ?? 0
        let validStatus = info.isWholeFile ? (200..<300).contains(status) : status == 206
        let validSize = info.isWholeFile ? size > 0 : size == info.expectedLength
        guard validStatus, validSize else {
            let failure: DownloadFailure
            if status == 401 || status == 403 {
                failure = .forbidden
            } else {
                failure = info.isWholeFile ? .unavailable : .incompleteTransfer
            }
            log.error("[\(info.transferID, privacy: .public)] block \(info.blockIndex, privacy: .public) invalid response status=\(status, privacy: .public) size=\(size, privacy: .public) expected=\(info.expectedLength, privacy: .public) whole=\(info.isWholeFile, privacy: .public)")
            recordOutcome(.failure(failure), taskID: taskID)
            return
        }

        let directory = Self.stagingDirectory(for: info.transferID)
        let destination = Self.blockFileURL(directory, index: info.blockIndex, isWholeFile: info.isWholeFile)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try? FileManager.default.removeItem(at: destination)
            try FileManager.default.moveItem(at: location, to: destination)
            recordOutcome(.success(info.isWholeFile ? size : info.expectedLength), taskID: taskID)
        } catch {
            recordOutcome(.failure(.incompleteTransfer), taskID: taskID)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let taskID = task.taskIdentifier
        lock.lock()
        finishedTaskIDs.insert(taskID)
        let storedInfo = taskInfoByID.removeValue(forKey: taskID)
        partialBytesByTask.removeValue(forKey: taskID)
        let outcome = taskOutcomes.removeValue(forKey: taskID)
        let info = storedInfo ?? Self.decodeTaskInfo(task.taskDescription)
        guard let info else {
            lock.unlock()
            return
        }
        let status = (task.response as? HTTPURLResponse)?.statusCode ?? -1
        var failure: DownloadFailure?
        if error != nil {
            failure = (status == 401 || status == 403) ? .forbidden : .incompleteTransfer
        } else if let outcome {
            if case .failure(let reason) = outcome { failure = reason }
        } else {
            failure = (status == 401 || status == 403) ? .forbidden : .incompleteTransfer
        }

        guard let waiter = waiters[info.transferID], waiter.isPrepared else {
            lock.unlock()
            return
        }
        guard waiter.reservedBlocks[info.blockIndex] == taskID else {
            lock.unlock()
            return
        }
        if let failure {
            if let error {
                let nsError = error as NSError
                log.error("[\(info.transferID, privacy: .public)] block \(info.blockIndex, privacy: .public) failed error=\(nsError.domain, privacy: .public)/\(nsError.code, privacy: .public) status=\(status, privacy: .public)")
            }
            if failure != .forbidden,
               (waiter.blockRetries[info.blockIndex] ?? 0) < 2 {
                waiter.blockRetries[info.blockIndex, default: 0] += 1
                waiter.reservedBlocks.removeValue(forKey: info.blockIndex)
                let attempt = waiter.blockRetries[info.blockIndex] ?? 0
                log.notice("[\(info.transferID, privacy: .public)] retrying block \(info.blockIndex, privacy: .public) attempt \(attempt, privacy: .public)")
                lock.unlock()
                schedule(blocks: [info.blockIndex], for: waiter)
                return
            }
            guard !waiter.failed, !waiter.isFinishing else {
                lock.unlock()
                return
            }
            waiter.failed = true
            waiters[info.transferID] = nil
            let continuation = waiter.continuation
            waiter.continuation = nil
            let otherTaskIDs = taskInfoByID
                .filter { $0.value.transferID == info.transferID }
                .map(\.key)
            for id in otherTaskIDs {
                taskInfoByID[id] = nil
                partialBytesByTask[id] = nil
            }
            lock.unlock()
            continuation?.resume(throwing: failure)
            cancelTasks(ids: otherTaskIDs)
            return
        }

        guard case .success(let bytes) = outcome else {
            lock.unlock()
            return
        }
        guard !waiter.failed, !waiter.isFinishing else {
            lock.unlock()
            return
        }
        if waiter.remaining.remove(info.blockIndex) != nil {
            waiter.completedBytes += bytes
        }
        waiter.reservedBlocks.removeValue(forKey: info.blockIndex)
        let progress = progressSnapshotLocked(waiter, force: true)
        let callback = waiter.onProgress
        let ready = waiter.remaining.isEmpty
        lock.unlock()

        if let progress { callback(progress) }
        if ready { finishIfReady(info.transferID) }
    }

    // MARK: - Assembly and completion

    private func finishIfReady(_ transferID: String) {
        lock.lock()
        guard let waiter = waiters[transferID],
              !waiter.failed,
              !waiter.isFinishing,
              waiter.remaining.isEmpty else {
            lock.unlock()
            return
        }
        waiter.isFinishing = true
        let job = AssemblyJob(
            transferID: transferID,
            stagingDirectory: waiter.stagingDirectory,
            destination: waiter.destination,
            totalBytes: waiter.totalBytes,
            totalBlocks: waiter.totalBlocks,
            isWholeFile: waiter.isWholeFile,
            label: waiter.label
        )
        lock.unlock()

        Task.detached(priority: .utility) { [weak self] in
            guard let self else { return }
            do {
                try Self.assemble(job)
                self.succeed(transferID)
            } catch {
                self.fail(transferID, error: DownloadFailure.wrapping(error))
            }
        }
    }

    private func succeed(_ transferID: String) {
        lock.lock()
        let waiter = waiters.removeValue(forKey: transferID)
        let continuation = waiter?.continuation
        waiter?.continuation = nil
        let leftoverIDs = taskInfoByID
            .filter { $0.value.transferID == transferID }
            .map(\.key)
        for id in leftoverIDs {
            taskInfoByID[id] = nil
            partialBytesByTask[id] = nil
        }
        lock.unlock()
        continuation?.resume(returning: ())
    }

    private func fail(_ transferID: String, error: Error) {
        var continuation: CheckedContinuation<Void, Error>?
        lock.lock()
        if let waiter = waiters.removeValue(forKey: transferID), !waiter.failed {
            waiter.failed = true
            continuation = waiter.continuation
            waiter.continuation = nil
        }
        let ids = taskInfoByID
            .filter { $0.value.transferID == transferID }
            .map(\.key)
        for id in ids {
            taskInfoByID[id] = nil
            partialBytesByTask[id] = nil
        }
        lock.unlock()
        continuation?.resume(throwing: error)
        cancelTasks(ids: ids)
    }

    private func cancel(transferID: String, deleteStaging: Bool) {
        lock.lock()
        let waiter = waiters.removeValue(forKey: transferID)
        waiter?.failed = true
        let continuation = waiter?.continuation
        waiter?.continuation = nil
        let ids = taskInfoByID
            .filter { $0.value.transferID == transferID }
            .map(\.key)
        for id in ids {
            taskInfoByID[id] = nil
            partialBytesByTask[id] = nil
        }
        lock.unlock()

        continuation?.resume(throwing: CancellationError())
        cancelTasks(ids: ids)
        if deleteStaging {
            Task.detached(priority: .utility) {
                try? FileManager.default.removeItem(at: Self.stagingDirectory(for: transferID))
            }
        }
    }

    private func cancelTasks(ids: [Int]) {
        guard !ids.isEmpty else { return }
        let wanted = Set(ids)
        session.getAllTasks { tasks in
            for task in tasks where wanted.contains(task.taskIdentifier) {
                task.cancel()
            }
        }
    }

    private func recordOutcome(_ outcome: TaskOutcome, taskID: Int) {
        lock.lock()
        taskOutcomes[taskID] = outcome
        lock.unlock()
    }

    private func allTasks() async -> [URLSessionTask] {
        let current = session
        return await withCheckedContinuation { continuation in
            current.getAllTasks { tasks in
                continuation.resume(returning: tasks)
            }
        }
    }

    private func progressSnapshotLocked(_ waiter: Waiter, force: Bool) -> DownloadTransferProgress? {
        let now = Date()
        if !force, now.timeIntervalSince(waiter.lastReportAt) < 0.2 { return nil }
        waiter.lastReportAt = now

        var partial: Int64 = 0
        for (taskID, info) in taskInfoByID where info.transferID == waiter.transferID {
            partial += partialBytesByTask[taskID] ?? 0
        }
        let delivered = waiter.completedBytes + partial
        let total: Int64
        if waiter.totalBytes > 0 {
            total = waiter.totalBytes
        } else if waiter.dynamicTotalBytes > 0 {
            total = max(delivered, waiter.dynamicTotalBytes)
        } else {
            total = 0
        }

        waiter.samples.append((now, delivered))
        while let first = waiter.samples.first, now.timeIntervalSince(first.0) > 5 {
            waiter.samples.removeFirst()
        }
        var bytesPerSecond: Double = 0
        var secondsRemaining: Double?
        if let first = waiter.samples.first, waiter.samples.count > 1 {
            let seconds = now.timeIntervalSince(first.0)
            if seconds > 0.25 {
                bytesPerSecond = max(0, Double(delivered - first.1) / seconds)
                if bytesPerSecond > 0, total > 0, delivered < total {
                    secondsRemaining = Double(total - delivered) / bytesPerSecond
                }
            }
        }
        return DownloadTransferProgress(
            delivered: delivered,
            total: total,
            bytesPerSecond: bytesPerSecond,
            secondsRemaining: secondsRemaining
        )
    }

    // MARK: - Static helpers

    private static func resolveTotalBytes(for request: URLRequest) async -> Int64 {
        if let url = request.url, let length = declaredLength(of: url), length > 0 {
            return length
        }
        if let probed = await RangedMediaDownloadService.probeTotalBytes(request: request), probed > 0 {
            return probed
        }
        return 0
    }

    private static func declaredLength(of url: URL) -> Int64? {
        URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?.first { $0.name == "clen" }?.value.flatMap(Int64.init)
    }

    private static func transferID(
        for destination: URL,
        request: URLRequest,
        label: String,
        totalBytes: Int64
    ) -> String {
        let itag = request.url.flatMap { url in
            URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?.first { $0.name == "itag" }?.value
        } ?? label
        let source = String(itag.filter { $0.isLetter || $0.isNumber }.prefix(16))
        let suffix = totalBytes > 0 ? "\(totalBytes)" : "whole"
        return "\(destination.lastPathComponent)-\(source.isEmpty ? "media" : source)-\(suffix)"
    }

    private static var transfersRoot: URL {
        AppDirectories.documents.deletingLastPathComponent()
            .appendingPathComponent("Library/Application Support/FreeTube/Transfers", isDirectory: true)
    }

    private static func stagingDirectory(for transferID: String) -> URL {
        transfersRoot.appendingPathComponent(transferID, isDirectory: true)
    }

    private static func blockFileURL(_ directory: URL, index: Int, isWholeFile: Bool) -> URL {
        directory.appendingPathComponent(isWholeFile ? "whole.part" : "block-\(index).part")
    }

    private static func expectedLength(
        index: Int,
        totalBytes: Int64,
        blockSize: Int64,
        isWholeFile: Bool
    ) -> Int64 {
        guard !isWholeFile else { return 0 }
        let start = Int64(index) * blockSize
        let end = min(totalBytes, start + blockSize)
        return end - start
    }

    private static func fileSize(_ url: URL) -> Int64? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attributes[.size] as? NSNumber else { return nil }
        return size.int64Value
    }

    private static func encodeTaskInfo(_ info: TaskInfo) -> String? {
        guard let data = try? JSONEncoder().encode(info) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private static func decodeTaskInfo(_ description: String?) -> TaskInfo? {
        guard let description, let data = description.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(TaskInfo.self, from: data)
    }

    private static func assemble(_ job: AssemblyJob) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: job.destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        let stagingDestination = job.destination.appendingPathExtension("assembling")
        try? fm.removeItem(at: stagingDestination)

        if job.isWholeFile {
            let source = blockFileURL(job.stagingDirectory, index: 0, isWholeFile: true)
            guard let size = fileSize(source), size > 0 else { throw DownloadFailure.incompleteTransfer }
            try fm.moveItem(at: source, to: stagingDestination)
        } else {
            guard fm.createFile(atPath: stagingDestination.path, contents: nil) else {
                throw CocoaError(.fileWriteUnknown)
            }
            let output = try FileHandle(forWritingTo: stagingDestination)
            defer { try? output.close() }
            var written: Int64 = 0
            for index in 0..<job.totalBlocks {
                let expected = expectedLength(
                    index: index, totalBytes: job.totalBytes, blockSize: blockSize, isWholeFile: false
                )
                let source = blockFileURL(job.stagingDirectory, index: index, isWholeFile: false)
                guard let size = fileSize(source), size == expected else {
                    throw DownloadFailure.incompleteTransfer
                }
                let input = try FileHandle(forReadingFrom: source)
                while let chunk = try input.read(upToCount: 1_048_576), !chunk.isEmpty {
                    try output.write(contentsOf: chunk)
                    written += Int64(chunk.count)
                }
                try input.close()
                // Reclaim each staged block as it is appended so peak usage stays near one copy.
                try? fm.removeItem(at: source)
            }
            try output.synchronize()
            guard written == job.totalBytes else { throw DownloadFailure.incompleteTransfer }
        }

        try? fm.removeItem(at: job.destination)
        try fm.moveItem(at: stagingDestination, to: job.destination)
        try? fm.removeItem(at: job.stagingDirectory)
    }
}
