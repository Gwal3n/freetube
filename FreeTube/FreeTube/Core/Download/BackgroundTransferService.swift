import Foundation
import OSLog
import UIKit

/// Durable ranged transfer with 4 MB blocks staged on disk. Runs in an app-owned session while
/// the app is active and hands unfinished blocks to a background `URLSession` when it isn't.
@available(iOS 17.0, *)
nonisolated final class BackgroundTransferService: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    static let shared = BackgroundTransferService()
    private static let sessionPrefix = "com.leshko.freetube.bg-transfers"
    /// A background session stays bound to the app container that created it. Keying the
    /// identifier to the current container avoids a daemon mapped to a stale container.
    static let sessionIdentifier: String = {
        let container = AppDirectories.documents.deletingLastPathComponent().lastPathComponent
        let suffix = String(container.filter { $0.isLetter || $0.isNumber || $0 == "-" }.prefix(12))
        return "\(sessionPrefix).\(suffix.isEmpty ? "default" : suffix)"
    }()
    private static let blockSize: Int64 = 4 * 1_024 * 1_024
    private static let maxConcurrentBlocks = 4

    private enum Transport: Hashable, Sendable {
        case background
        case foreground
    }

    private struct TaskKey: Hashable, Sendable {
        let transport: Transport
        let taskID: Int
    }

    private static let launchID = UUID()
    private struct TaskInfo: Codable, Sendable {
        let launchID: UUID?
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
        var reservedBlocks: [Int: TaskKey] = [:]
        var transport: Transport = .background
        var isPrepared = false
        var isFinishing = false
        var failed = false
        var blockRetries: [Int: Int] = [:]
        var parkedBlocks: Set<Int> = []
        var dynamicTotalBytes: Int64 = 0
        var highWaterDelivered: Int64 = 0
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
    private static let backgroundFailedKey = "com.leshko.freetube.backgroundSessionFailed.v1"
    private enum BackgroundHealth {
        case unknown
        case healthy
        case failed
    }
    private var backgroundHealth: BackgroundHealth = .unknown
    private var backgroundProbeTaskID: Int?
    private var backgroundProbeRetryAt: Date?
    private var backgroundSessionInstance: URLSession?
    private var foregroundSessionInstance: URLSession?
    private var waiters: [String: Waiter] = [:]
    private var taskInfoByID: [TaskKey: TaskInfo] = [:]
    private var partialBytesByTask: [TaskKey: Int64] = [:]
    private var taskOutcomes: [TaskKey: TaskOutcome] = [:]
    private var backgroundCompletionHandler: (() -> Void)?
    private var appIsActive = true

    private override init() {
        if let failedAt = UserDefaults.standard.object(forKey: Self.backgroundFailedKey) as? Date,
           (0..<3600).contains(-failedAt.timeIntervalSinceNow) {
            backgroundHealth = .failed
        }
        super.init()
    }

    func start() {
        _ = backgroundSession
    }

    var isAppActive: Bool {
        lock.lock()
        defer { lock.unlock() }
        return appIsActive
    }

    func updateAppActive(_ active: Bool) {
        lock.lock()
        guard appIsActive != active else {
            lock.unlock()
            return
        }
        appIsActive = active
        if !active {
            lock.unlock()
            return
        }
        let target: Transport = .foreground
        var handoffs: [(waiter: Waiter, keys: [TaskKey], blocks: [Int])] = []
        var resumedWaiters: [Waiter] = []
        for (_, waiter) in waiters {
            guard !waiter.failed, !waiter.isFinishing else { continue }
            guard waiter.isPrepared else {
                waiter.transport = target
                continue
            }
            if waiter.transport != target {
                let switched = switchTransportLocked(waiter, to: target)
                handoffs.append((waiter, switched.keys, switched.blocks))
            } else if !waiter.parkedBlocks.isEmpty {
                waiter.parkedBlocks.removeAll()
                resumedWaiters.append(waiter)
            }
        }
        lock.unlock()

        for handoff in handoffs {
            cancelTasks(keys: handoff.keys)
            scheduleAvailable(for: handoff.waiter)
            finishIfReady(handoff.waiter.transferID)
        }
        for waiter in resumedWaiters {
            scheduleAvailable(for: waiter)
            finishIfReady(waiter.transferID)
        }
    }

    func handOffForegroundTransfersToBackground() {
        lock.lock()
        guard !appIsActive else {
            lock.unlock()
            return
        }
        guard backgroundHealth == .healthy else {
            lock.unlock()
            log.notice("Background session unavailable; keeping transfers in foreground")
            return
        }
        var handoffs: [(waiter: Waiter, keys: [TaskKey], blocks: [Int])] = []
        for (_, waiter) in waiters {
            guard !waiter.failed, !waiter.isFinishing else { continue }
            guard waiter.isPrepared else {
                waiter.transport = .background
                continue
            }
            guard waiter.transport == .foreground else { continue }
            let switched = switchTransportLocked(waiter, to: .background)
            handoffs.append((waiter, switched.keys, switched.blocks))
        }
        lock.unlock()

        for handoff in handoffs {
            cancelTasks(keys: handoff.keys)
            scheduleAvailable(for: handoff.waiter)
            finishIfReady(handoff.waiter.transferID)
            if !handoff.blocks.isEmpty {
                armBackgroundWatchdog(for: handoff.waiter)
            }
        }
    }

    private var backgroundSession: URLSession {
        lock.lock()
        defer { lock.unlock() }
        if let backgroundSessionInstance { return backgroundSessionInstance }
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
        backgroundSessionInstance = created
        log.info("Background session ready id=\(Self.sessionIdentifier, privacy: .public)")
        return created
    }

    private var foregroundSession: URLSession {
        lock.lock()
        defer { lock.unlock() }
        if let foregroundSessionInstance { return foregroundSessionInstance }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 60 * 60
        configuration.httpMaximumConnectionsPerHost = 8
        let queue = OperationQueue()
        queue.name = "BackgroundTransferService.foreground"
        queue.maxConcurrentOperationCount = 1
        let created = URLSession(configuration: configuration, delegate: self, delegateQueue: queue)
        foregroundSessionInstance = created
        return created
    }

    private func transport(for session: URLSession) -> Transport {
        lock.lock()
        defer { lock.unlock() }
        return session === foregroundSessionInstance ? .foreground : .background
    }

    private func transportAndSession(for waiter: Waiter) -> (Transport, URLSession) {
        lock.lock()
        let transport = waiter.transport
        lock.unlock()
        return (transport, transport == .background ? backgroundSession : foregroundSession)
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
            BackgroundTransferService.shared.updateAppActive(UIApplication.shared.applicationState != .background)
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
        waiter.transport = (appIsActive || backgroundHealth != .healthy) ? .foreground : .background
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
                        Task { self.prepare(waiter) }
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
        log.info("[\(label, privacy: .public)] ranged transfer wrote \(bytes, privacy: .public) bytes in \(String(format: "%.1f", seconds), privacy: .public)s (\(String(format: "%.2f", rate), privacy: .public) MB/s)")
    }

    // MARK: - Preparation + scheduling

    private func prepare(_ waiter: Waiter) {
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

            cancelExistingTasks(for: waiter.transferID)

            var initialProgress: DownloadTransferProgress?
            var transport: Transport = .background
            lock.lock()
            guard waiters[waiter.transferID] === waiter, !waiter.failed else {
                lock.unlock()
                return
            }
            waiter.totalBytes = totalBytes
            waiter.blockSize = blockSize
            waiter.totalBlocks = totalBlocks
            waiter.isWholeFile = isWholeFile
            transport = waiter.transport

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
            waiter.highWaterDelivered = completed
            waiter.remaining = remaining
            waiter.samples = [(Date(), completed)]

            for (key, info) in taskInfoByID where info.transferID == waiter.transferID {
                taskInfoByID[key] = nil
                partialBytesByTask[key] = nil
                taskOutcomes[key] = nil
            }
            waiter.isPrepared = true
            let reusedBlocks = totalBlocks - remaining.count
            log.info("[\(waiter.label, privacy: .public)] prepared \(reusedBlocks, privacy: .public)/\(totalBlocks, privacy: .public) blocks, reusing \(completed, privacy: .public) bytes, queued \(remaining.count, privacy: .public), concurrency \(Self.maxConcurrentBlocks, privacy: .public), transport=\(String(describing: transport), privacy: .public)")
            initialProgress = progressSnapshotLocked(waiter, force: true)
            lock.unlock()

            if let initialProgress { waiter.onProgress(initialProgress) }
            if transport == .foreground {
                startBackgroundProbeIfNeeded(with: waiter.request)
                Task { @MainActor in
                    guard LogFileWriter.shared.isEnabled else { return }
                    self.runControlsOnce()
                }
            }
            scheduleAvailable(for: waiter)
            finishIfReady(waiter.transferID)
            if transport == .background, !remaining.isEmpty {
                armBackgroundWatchdog(for: waiter)
            }
        } catch {
            fail(waiter.transferID, error: DownloadFailure.wrapping(error))
        }
    }

    private func scheduleAvailable(for waiter: Waiter) {
        while true {
            let (transport, activeSession) = transportAndSession(for: waiter)
            lock.lock()
            guard waiter.transport == transport,
                  waiters[waiter.transferID] === waiter,
                  !waiter.failed,
                  !waiter.isFinishing,
                  waiter.reservedBlocks.count < Self.maxConcurrentBlocks,
                  let index = waiter.remaining.sorted().first(where: {
                      waiter.reservedBlocks[$0] == nil && !waiter.parkedBlocks.contains($0)
                  }) else {
                lock.unlock()
                return
            }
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
            let info = TaskInfo(
                launchID: Self.launchID,
                transferID: waiter.transferID,
                blockIndex: index,
                start: start,
                end: end,
                expectedLength: expected,
                totalBytes: waiter.totalBytes,
                totalBlocks: waiter.totalBlocks,
                isWholeFile: waiter.isWholeFile
            )
            var request = waiter.request
            if !waiter.isWholeFile {
                request.setValue("bytes=\(start)-\(end)", forHTTPHeaderField: "Range")
                request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
            }
            lock.unlock()

            guard let description = Self.encodeTaskInfo(info) else {
                fail(waiter.transferID, error: DownloadFailure.unavailable)
                return
            }
            let task = activeSession.downloadTask(with: request)
            task.taskDescription = description
            let key = TaskKey(transport: transport, taskID: task.taskIdentifier)

            var shouldResume = false
            lock.lock()
            if waiter.transport == transport,
               waiters[waiter.transferID] === waiter,
               !waiter.failed,
               !waiter.isFinishing,
               waiter.reservedBlocks.count < Self.maxConcurrentBlocks,
               waiter.remaining.contains(index),
               waiter.reservedBlocks[index] == nil {
                taskInfoByID[key] = info
                waiter.reservedBlocks[index] = key
                shouldResume = true
            }
            lock.unlock()

            if shouldResume {
                task.resume()
            } else {
                task.cancel()
                return
            }
        }
    }

    private func armBackgroundWatchdog(for waiter: Waiter) {
        Task.detached(priority: .utility) { [weak self, weak waiter] in
            try? await Task.sleep(nanoseconds: 6_000_000_000)
            guard let self, let waiter else { return }
            self.switchToForegroundIfStalled(waiter)
        }
    }

    private static func isBackgroundFileError(_ error: NSError) -> Bool {
        error.domain == NSURLErrorDomain && [-3000, -3001, -3002, -3003].contains(error.code)
    }

    private static func fileFailure(_ error: NSError) -> String {
        var codes = ["\(error.domain)/\(error.code)"]
        var cause = error
        for _ in 0..<4 {
            guard let next = cause.userInfo[NSUnderlyingErrorKey] as? NSError else { break }
            codes.append("\(next.domain)/\(next.code)")
            cause = next
        }
        return codes.joined(separator: " -> ")
    }

    private static func storageDiagnostic() -> String {
        let fm = FileManager.default
        let root = transfersRoot
        let exists = fm.fileExists(atPath: root.path)
        let writable = fm.isWritableFile(atPath: root.path)
        let capacity = (try? root.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
            .volumeAvailableCapacityForImportantUsage ?? 0
        return "rootExists=\(exists) writable=\(writable) free=\(capacity)"
    }

    private func markBackgroundSessionFailedLocked(reason: String) {
        guard backgroundHealth != .failed else { return }
        backgroundHealth = .failed
        backgroundProbeTaskID = nil
        backgroundProbeRetryAt = nil
        UserDefaults.standard.set(Date(), forKey: Self.backgroundFailedKey)
        log.notice("Background session unavailable: \(reason, privacy: .public)")
    }

    private func markBackgroundSessionFailed(reason: String) {
        lock.lock()
        markBackgroundSessionFailedLocked(reason: reason)
        lock.unlock()
    }

    private static let controlPrefix = "FreeTubeControl:"
    @MainActor private var ranControls = false

    @MainActor private func runControlsOnce() {
        guard !ranControls, let url = URL(string: "https://www.apple.com/library/test/success.html") else { return }
        ranControls = true
        let config = URLSessionConfiguration.background(withIdentifier: "\(Self.sessionPrefix).control.\(UUID().uuidString)")
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.sessionSendsLaunchEvents = false
        config.timeoutIntervalForResource = 60
        let fresh = URLSession(configuration: config, delegate: self, delegateQueue: nil)
        for (name, session) in [("foreground", foregroundSession), ("existing", backgroundSession), ("fresh", fresh)] {
            let task = session.downloadTask(with: url)
            task.taskDescription = Self.controlPrefix + name
            log.info("Control started: \(name, privacy: .public)")
            task.resume()
            Task.detached(priority: .utility) { [weak self] in
                try? await Task.sleep(for: .seconds(45))
                guard task.state != .completed else { return }
                self?.logBackgroundProbeTask(task, phase: "control \(name) timeout")
                task.cancel()
            }
        }
    }

    private func startBackgroundProbeIfNeeded(with request: URLRequest) {
        lock.lock()
        let retryDue = backgroundProbeRetryAt.map { $0 <= Date() } ?? true
        guard backgroundHealth == .unknown, backgroundProbeTaskID == nil, retryDue else {
            lock.unlock()
            return
        }
        lock.unlock()

        var probe = request
        probe.setValue("bytes=0-0", forHTTPHeaderField: "Range")
        probe.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        let task = backgroundSession.downloadTask(with: probe)

        lock.lock()
        guard backgroundHealth == .unknown, backgroundProbeTaskID == nil else {
            lock.unlock()
            task.cancel()
            return
        }
        backgroundProbeTaskID = task.taskIdentifier
        lock.unlock()
        task.resume()
        let taskID = task.taskIdentifier
        log.info("Probing background session task=\(taskID, privacy: .public) host=\(probe.url?.host ?? "unknown", privacy: .public)")

        Task.detached(priority: .utility) { [weak self] in
            try? await Task.sleep(nanoseconds: 6_000_000_000)
            self?.logBackgroundProbeSnapshot(taskID: taskID)
            try? await Task.sleep(nanoseconds: 24_000_000_000)
            self?.backgroundProbeTimedOut(taskID: taskID)
        }
    }

    private func logBackgroundProbeSnapshot(taskID: Int) {
        lock.lock()
        let tracked = backgroundProbeTaskID == taskID && backgroundHealth == .unknown
        lock.unlock()
        guard tracked else { return }
        backgroundSession.getAllTasks { [weak self] tasks in
            guard let self else { return }
            guard let task = tasks.first(where: { $0.taskIdentifier == taskID }) else {
                self.log.notice("Background probe 6s: task \(taskID, privacy: .public) not present in session")
                return
            }
            self.logBackgroundProbeTask(task, phase: "6s")
        }
    }

    private func logBackgroundProbeTask(_ task: URLSessionTask, phase: String) {
        let status = (task.response as? HTTPURLResponse)?.statusCode ?? -1
        let error = task.error.map { Self.fileFailure($0 as NSError) } ?? "none"
        let storage = Self.storageDiagnostic()
        log.notice("Background probe \(phase, privacy: .public): task=\(task.taskIdentifier, privacy: .public) state=\(task.state.rawValue, privacy: .public) received=\(task.countOfBytesReceived, privacy: .public) expected=\(task.countOfBytesExpectedToReceive, privacy: .public) status=\(status, privacy: .public) error=\(error, privacy: .public) storage=\(storage, privacy: .public)")
        Task { @MainActor [log = self.log] in
            let app = UIApplication.shared
            log.info("Background probe \(phase, privacy: .public): appState=\(app.applicationState.rawValue, privacy: .public) protectedData=\(app.isProtectedDataAvailable, privacy: .public) backgroundTime=\(app.backgroundTimeRemaining, privacy: .public)")
        }
    }

    private func backgroundProbeTimedOut(taskID: Int) {
        lock.lock()
        guard backgroundProbeTaskID == taskID, backgroundHealth == .unknown else {
            lock.unlock()
            return
        }
        backgroundProbeTaskID = nil
        backgroundProbeRetryAt = Date().addingTimeInterval(300)
        lock.unlock()
        log.notice("Background session probe timed out after 30s; retrying in 5 minutes")
        backgroundSession.getAllTasks { [weak self] tasks in
            guard let self else { return }
            if let task = tasks.first(where: { $0.taskIdentifier == taskID }) {
                self.logBackgroundProbeTask(task, phase: "timeout")
                task.cancel()
            } else {
                self.log.notice("Background probe timeout: task \(taskID, privacy: .public) missing")
            }
        }
    }

    private func handleBackgroundProbeCompletion(key: TaskKey, response: URLResponse?, error: Error?) -> Bool {
        lock.lock()
        guard backgroundProbeTaskID == key.taskID else {
            lock.unlock()
            return false
        }
        lock.unlock()
        if let error {
            let nsError = error as NSError
            let summary = Self.fileFailure(nsError)
            if Self.isBackgroundFileError(nsError) {
                markBackgroundSessionFailed(reason: "probe error \(summary)")
            } else {
                lock.lock()
                if backgroundProbeTaskID == key.taskID {
                    backgroundProbeTaskID = nil
                    backgroundProbeRetryAt = Date().addingTimeInterval(300)
                }
                lock.unlock()
                log.notice("Background session probe error: \(summary, privacy: .public)")
            }
            return true
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? -1
        guard status == 206 || (200..<300).contains(status) else {
            lock.lock()
            if backgroundProbeTaskID == key.taskID {
                backgroundProbeTaskID = nil
                backgroundProbeRetryAt = Date().addingTimeInterval(300)
            }
            lock.unlock()
            log.notice("Background session probe rejected: status=\(status, privacy: .public)")
            return true
        }
        lock.lock()
        guard backgroundProbeTaskID == key.taskID else {
            lock.unlock()
            return true
        }
        backgroundHealth = .healthy
        backgroundProbeTaskID = nil
        lock.unlock()
        log.info("Background session probe succeeded")
        return true
    }

    private func switchToForegroundIfStalled(_ waiter: Waiter) {
        lock.lock()
        guard appIsActive,
              waiters[waiter.transferID] === waiter,
              !waiter.failed,
              !waiter.isFinishing,
              waiter.transport == .background else {
            lock.unlock()
            return
        }
        var hasBytes = false
        for (key, info) in taskInfoByID where info.transferID == waiter.transferID {
            if (partialBytesByTask[key] ?? 0) > 0 {
                hasBytes = true
                break
            }
        }
        if hasBytes {
            lock.unlock()
            return
        }
        let switched = switchTransportLocked(waiter, to: .foreground)
        lock.unlock()
        log.notice("[\(waiter.label, privacy: .public)] background session silent; switching to foreground")
        cancelTasks(keys: switched.keys)
        scheduleAvailable(for: waiter)
        finishIfReady(waiter.transferID)
    }

    /// Assumes `lock` is held. Returns the tasks to cancel and blocks to reschedule.
    private func switchTransportLocked(_ waiter: Waiter, to target: Transport) -> (keys: [TaskKey], blocks: [Int]) {
        waiter.transport = target
        waiter.blockRetries.removeAll()
        waiter.parkedBlocks.removeAll()
        waiter.reservedBlocks.removeAll()
        var keys: [TaskKey] = []
        for (key, info) in taskInfoByID where info.transferID == waiter.transferID {
            keys.append(key)
            taskInfoByID[key] = nil
            partialBytesByTask[key] = nil
            taskOutcomes[key] = nil
        }
        reconcileCompletedBlocksLocked(waiter)
        waiter.samples = [(Date(), waiter.completedBytes)]
        let blocks = waiter.remaining.sorted()
        let name = target == .foreground ? "foreground" : "background"
        log.notice("[\(waiter.label, privacy: .public)] switching \(blocks.count, privacy: .public) blocks to \(name, privacy: .public) transfer")
        return (keys, blocks)
    }

    private func reconcileCompletedBlocksLocked(_ waiter: Waiter) {
        if waiter.isWholeFile {
            guard waiter.remaining.contains(0) else { return }
            let source = Self.blockFileURL(waiter.stagingDirectory, index: 0, isWholeFile: true)
            if let size = Self.fileSize(source), size > 0 {
                waiter.remaining.remove(0)
                waiter.parkedBlocks.remove(0)
                waiter.completedBytes += size
            }
            return
        }
        for index in Array(waiter.remaining) {
            let expected = Self.expectedLength(
                index: index, totalBytes: waiter.totalBytes, blockSize: waiter.blockSize, isWholeFile: false
            )
            let source = Self.blockFileURL(waiter.stagingDirectory, index: index, isWholeFile: false)
            guard let size = Self.fileSize(source), size == expected else { continue }
            waiter.remaining.remove(index)
            waiter.parkedBlocks.remove(index)
            waiter.completedBytes += expected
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
        let key = TaskKey(transport: transport(for: session), taskID: downloadTask.taskIdentifier)
        var progress: DownloadTransferProgress?
        var callback: (@Sendable (DownloadTransferProgress) -> Void)?
        lock.lock()
        if let info = taskInfoByID[key] {
            partialBytesByTask[key] = totalBytesWritten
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
        if let label = downloadTask.taskDescription, label.hasPrefix(Self.controlPrefix) {
            do {
                let bytes = try Data(contentsOf: location).count
                log.info("\(label, privacy: .public) readable temp file bytes=\(bytes, privacy: .public)")
            } catch {
                log.error("\(label, privacy: .public) temp read failed: \(Self.fileFailure(error as NSError), privacy: .public)")
            }
            return
        }
        let taskID = downloadTask.taskIdentifier
        let key = TaskKey(transport: transport(for: session), taskID: taskID)
        guard let info = Self.decodeTaskInfo(downloadTask.taskDescription) else { return }
        lock.lock()
        guard taskInfoByID[key]?.transferID == info.transferID,
              let waiter = waiters[info.transferID],
              waiter.isPrepared,
              !waiter.failed,
              !waiter.isFinishing,
              waiter.reservedBlocks[info.blockIndex] == key else {
            lock.unlock()
            return
        }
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
            taskOutcomes[key] = .failure(failure)
            lock.unlock()
            log.error("[\(info.transferID, privacy: .public)] block \(info.blockIndex, privacy: .public) invalid response status=\(status, privacy: .public) size=\(size, privacy: .public) expected=\(info.expectedLength, privacy: .public) whole=\(info.isWholeFile, privacy: .public)")
            return
        }

        let directory = Self.stagingDirectory(for: info.transferID)
        let destination = Self.blockFileURL(directory, index: info.blockIndex, isWholeFile: info.isWholeFile)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try? FileManager.default.removeItem(at: destination)
            try FileManager.default.moveItem(at: location, to: destination)
            taskOutcomes[key] = .success(info.isWholeFile ? size : info.expectedLength)
        } catch {
            taskOutcomes[key] = .failure(.incompleteTransfer)
            let nsError = error as NSError
            log.error("[\(info.transferID, privacy: .public)] block \(info.blockIndex, privacy: .public) could not stage file: \(Self.fileFailure(nsError), privacy: .public) status=\(status, privacy: .public) size=\(size, privacy: .public) expected=\(info.expectedLength, privacy: .public)")
        }
        lock.unlock()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let label = task.taskDescription, label.hasPrefix(Self.controlPrefix) {
            let result = error.map { Self.fileFailure($0 as NSError) } ?? "none"
            log.info("\(label, privacy: .public) completed error=\(result, privacy: .public)")
            logBackgroundProbeTask(task, phase: label)
            return
        }
        let key = TaskKey(transport: transport(for: session), taskID: task.taskIdentifier)
        if key.transport == .background,
           handleBackgroundProbeCompletion(key: key, response: task.response, error: error) {
            return
        }
        lock.lock()
        let storedInfo = taskInfoByID.removeValue(forKey: key)
        partialBytesByTask.removeValue(forKey: key)
        let outcome = taskOutcomes.removeValue(forKey: key)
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
        guard waiter.reservedBlocks[info.blockIndex] == key else {
            lock.unlock()
            return
        }
        if let failure {
            if let error {
                let nsError = error as NSError
                log.error("[\(info.transferID, privacy: .public)] block \(info.blockIndex, privacy: .public) failed error=\(Self.fileFailure(nsError), privacy: .public) status=\(status, privacy: .public)")
                if key.transport == .background, Self.isBackgroundFileError(nsError) {
                    markBackgroundSessionFailedLocked(reason: "block error \(Self.fileFailure(nsError))")
                }
            }
            if failure != .forbidden, key.transport == .foreground, !appIsActive {
                waiter.reservedBlocks.removeValue(forKey: info.blockIndex)
                waiter.parkedBlocks.insert(info.blockIndex)
                lock.unlock()
                scheduleAvailable(for: waiter)
                return
            }
            if failure != .forbidden, waiter.transport == .background, backgroundHealth == .failed {
                let switched = switchTransportLocked(waiter, to: .foreground)
                lock.unlock()
                cancelTasks(keys: switched.keys)
                scheduleAvailable(for: waiter)
                finishIfReady(info.transferID)
                return
            }
            if failure != .forbidden,
               (waiter.blockRetries[info.blockIndex] ?? 0) < 2 {
                waiter.blockRetries[info.blockIndex, default: 0] += 1
                waiter.reservedBlocks.removeValue(forKey: info.blockIndex)
                let attempt = waiter.blockRetries[info.blockIndex] ?? 0
                log.notice("[\(info.transferID, privacy: .public)] retrying block \(info.blockIndex, privacy: .public) attempt \(attempt, privacy: .public)")
                lock.unlock()
                scheduleAvailable(for: waiter)
                return
            }
            if failure != .forbidden, waiter.transport == .background {
                if appIsActive {
                    let switched = switchTransportLocked(waiter, to: .foreground)
                    lock.unlock()
                    cancelTasks(keys: switched.keys)
                    scheduleAvailable(for: waiter)
                    finishIfReady(info.transferID)
                    return
                }
                waiter.reservedBlocks.removeValue(forKey: info.blockIndex)
                waiter.parkedBlocks.insert(info.blockIndex)
                lock.unlock()
                scheduleAvailable(for: waiter)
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
                taskOutcomes[id] = nil
            }
            lock.unlock()
            continuation?.resume(throwing: failure)
            cancelTasks(keys: otherTaskIDs)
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
        if ready {
            finishIfReady(info.transferID)
        } else {
            scheduleAvailable(for: waiter)
        }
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
            taskOutcomes[id] = nil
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
            taskOutcomes[id] = nil
        }
        lock.unlock()
        continuation?.resume(throwing: error)
        cancelTasks(keys: ids)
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
            taskOutcomes[id] = nil
        }
        lock.unlock()

        continuation?.resume(throwing: CancellationError())
        cancelTasks(keys: ids)
        if deleteStaging {
            Task.detached(priority: .utility) {
                try? FileManager.default.removeItem(at: Self.stagingDirectory(for: transferID))
            }
        }
    }

    private func cancelTasks(keys: [TaskKey]) {
        guard !keys.isEmpty else { return }
        let backgroundIDs = Set(keys.filter { $0.transport == .background }.map(\.taskID))
        let foregroundIDs = Set(keys.filter { $0.transport == .foreground }.map(\.taskID))
        if !backgroundIDs.isEmpty {
            backgroundSession.getAllTasks { tasks in
                for task in tasks where backgroundIDs.contains(task.taskIdentifier) {
                    task.cancel()
                }
            }
        }
        if !foregroundIDs.isEmpty {
            foregroundSession.getAllTasks { tasks in
                for task in tasks where foregroundIDs.contains(task.taskIdentifier) {
                    task.cancel()
                }
            }
        }
    }

    private func cancelExistingTasks(for transferID: String) {
        backgroundSession.getAllTasks { tasks in
            for task in tasks {
                guard let info = Self.decodeTaskInfo(task.taskDescription),
                      info.transferID == transferID, info.launchID != Self.launchID else { continue }
                task.cancel()
            }
        }
    }

    private func progressSnapshotLocked(_ waiter: Waiter, force: Bool) -> DownloadTransferProgress? {
        let now = Date()
        if !force, now.timeIntervalSince(waiter.lastReportAt) < 0.2 { return nil }
        waiter.lastReportAt = now

        var partial: Int64 = 0
        for (key, info) in taskInfoByID where info.transferID == waiter.transferID {
            partial += partialBytesByTask[key] ?? 0
        }
        let actualDelivered = waiter.completedBytes + partial
        waiter.highWaterDelivered = max(waiter.highWaterDelivered, actualDelivered)
        let delivered = waiter.highWaterDelivered
        let total: Int64
        if waiter.totalBytes > 0 {
            total = waiter.totalBytes
        } else if waiter.dynamicTotalBytes > 0 {
            total = max(delivered, waiter.dynamicTotalBytes)
        } else {
            total = 0
        }

        waiter.samples.append((now, actualDelivered))
        while let first = waiter.samples.first, now.timeIntervalSince(first.0) > 5 {
            waiter.samples.removeFirst()
        }
        var bytesPerSecond: Double = 0
        var secondsRemaining: Double?
        if let first = waiter.samples.first, waiter.samples.count > 1 {
            let seconds = now.timeIntervalSince(first.0)
            if seconds > 0.25 {
                bytesPerSecond = max(0, Double(actualDelivered - first.1) / seconds)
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
