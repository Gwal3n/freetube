import Foundation
import OSLog

/// Long-lived background `URLSession` for media transfers. A background session is owned by the system,
/// so a download keeps running while the app is suspended, and the app is relaunched to hand over the
/// finished files. Nothing here depends on UIKit background task time.
@available(iOS 17.0, *)
nonisolated final class BackgroundTransferService: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    static let shared = BackgroundTransferService()
    static let sessionIdentifier = "com.leshko.freetube.media-transfers"

    /// About 64 ranged requests per file, between 4 and 16 MB. Parts stream to disk, so a bigger
    /// chunk costs retry granularity, not memory.
    private static func chunkLength(for totalBytes: Int64) -> Int64 {
        min(16 * 1024 * 1024, max(4 * 1024 * 1024, totalBytes / 64))
    }

    private let log = AppLog(subsystem: "com.leshko.freetube", category: "DownloadTransfer")
    private let lock = NSLock()
    private var partURLs: [Int: URL] = [:]
    private var expectedStatuses: [Int: Int] = [:]
    private var progressHandlers: [Int: @Sendable (Int64, Int64) -> Void] = [:]
    private var completions: [Int: CheckedContinuation<Void, Error>] = [:]
    private var sessionCompletion: (() -> Void)?
    private var session: URLSession!

    private override init() {
        super.init()
        let configuration = URLSessionConfiguration.background(withIdentifier: Self.sessionIdentifier)
        // `false` keeps transfers moving at full rate instead of waiting for charging and Wi-Fi.
        configuration.isDiscretionary = false
        configuration.sessionSendsLaunchEvents = true
        configuration.waitsForConnectivity = true
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpShouldSetCookies = false
        configuration.httpMaximumConnectionsPerHost = 32
        configuration.timeoutIntervalForRequest = 60
        configuration.timeoutIntervalForResource = 6 * 60 * 60
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 32
        queue.qualityOfService = .utility
        session = URLSession(configuration: configuration, delegate: self, delegateQueue: queue)
    }

    /// Called from the app delegate when the system relaunches the app for finished transfers.
    static func handleEvents(identifier: String, completionHandler: @escaping () -> Void) {
        guard identifier == sessionIdentifier else {
            completionHandler()
            return
        }
        shared.storeSessionCompletion(completionHandler)
    }

    /// Removes part files a terminated run left behind. Runs before the first transfer starts.
    static func removeOrphansAtLaunch() {
        let directory = AppDirectories.documents
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else { return }
        for name in names where name.contains(".part-") {
            try? FileManager.default.removeItem(at: directory.appendingPathComponent(name))
        }
    }

    // MARK: - Transfers

    /// One request into `destination`.
    func download(
        request: URLRequest,
        to destination: URL,
        onProgress: @escaping @Sendable (Int64, Int64) -> Void
    ) async throws {
        try? FileManager.default.removeItem(at: destination)
        try createDirectory(for: destination)
        _ = try await transfer(request, to: destination, expecting: nil, onProgress: onProgress)
    }

    /// Ranged parallel requests into `destination`, assembled in order once every part is on disk.
    func downloadRanges(
        request: URLRequest,
        to destination: URL,
        totalBytes: Int64,
        concurrency: Int,
        onProgress: @escaping @Sendable (Int64, Int64) -> Void
    ) async throws {
        let parts = Self.parts(for: destination, totalBytes: totalBytes)
        let counter = ProgressCounter(total: totalBytes, handler: onProgress)
        let limit = max(1, min(concurrency, parts.count))

        try? FileManager.default.removeItem(at: destination)
        defer { parts.forEach { try? FileManager.default.removeItem(at: $0.url) } }

        try await withThrowingTaskGroup(of: Int64.self) { group in
            var next = 0
            while next < limit {
                let part = parts[next]
                group.addTask { try await self.downloadPart(part, request: request) }
                next += 1
            }
            while let written = try await group.next() {
                counter.add(written)
                if next < parts.count {
                    let part = parts[next]
                    group.addTask { try await self.downloadPart(part, request: request) }
                    next += 1
                }
            }
        }

        guard counter.completed == totalBytes else {
            throw DownloadFailure.incompleteTransfer
        }
        try Self.assemble(parts.map(\.url), into: destination)
    }

    /// Returns the bytes the part actually received; a short part would corrupt the assembled file.
    private func downloadPart(_ part: Part, request: URLRequest) async throws -> Int64 {
        var ranged = request
        ranged.setValue("bytes=\(part.start)-\(part.end)", forHTTPHeaderField: "Range")
        ranged.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        _ = try await transfer(ranged, to: part.url, expecting: 206, onProgress: { _, _ in })
        let written = (try? FileManager.default.attributesOfItem(atPath: part.url.path)[.size] as? NSNumber)?.int64Value ?? 0
        guard written == part.length else {
            throw DownloadFailure.incompleteTransfer
        }
        return written
    }

    private func transfer(
        _ request: URLRequest,
        to destination: URL,
        expecting expectedStatus: Int?,
        onProgress: @escaping @Sendable (Int64, Int64) -> Void
    ) async throws -> HTTPURLResponse {
        try Task.checkCancellation()
        try createDirectory(for: destination)
        let task = session.downloadTask(with: request)
        let identifier = task.taskIdentifier
        lock.lock()
        partURLs[identifier] = destination
        expectedStatuses[identifier] = expectedStatus
        progressHandlers[identifier] = onProgress
        lock.unlock()

        try await waitForCompletion(of: task, identifier: identifier)

        guard let response = task.response as? HTTPURLResponse else {
            throw DownloadFailure.unavailable
        }
        guard expectedStatus == nil || response.statusCode == expectedStatus else {
            throw response.statusCode == 200 ? DownloadFailure.incompleteTransfer : DownloadFailure.unavailable
        }
        return response
    }

    private func waitForCompletion(of task: URLSessionDownloadTask, identifier: Int) async throws {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                lock.lock()
                completions[identifier] = continuation
                lock.unlock()
                // A task cancelled before `resume()` never calls back, so settle the waiter here.
                if Task.isCancelled {
                    finish(identifier, .failure(CancellationError()))
                    return
                }
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }

    // MARK: - Session delegate

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        let identifier = downloadTask.taskIdentifier
        lock.lock()
        let destination = partURLs[identifier]
        let expectedStatus = expectedStatuses[identifier]
        lock.unlock()

        guard let destination else { return }
        guard let response = downloadTask.response as? HTTPURLResponse else {
            finish(identifier, .failure(DownloadFailure.unavailable))
            return
        }
        let status = response.statusCode
        guard (200..<300).contains(status), expectedStatus == nil || status == expectedStatus else {
            let failure: DownloadFailure = status == 401 || status == 403 ? .forbidden : .unavailable
            log.error("transfer failed HTTP \(status, privacy: .public) for \(destination.lastPathComponent, privacy: .public)")
            finish(identifier, .failure(failure))
            return
        }
        do {
            // The temporary file is only valid inside this callback.
            try? FileManager.default.removeItem(at: destination)
            try FileManager.default.moveItem(at: location, to: destination)
        } catch {
            log.error("could not keep \(destination.lastPathComponent, privacy: .public): \(error, privacy: .public)")
            finish(identifier, .failure(DownloadFailure.incompleteTransfer))
        }
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        lock.lock()
        let handler = progressHandlers[downloadTask.taskIdentifier]
        lock.unlock()
        handler?(totalBytesWritten, totalBytesExpectedToWrite)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let identifier = task.taskIdentifier
        guard let error else {
            // Success: `didFinishDownloadingTo` has already moved the file into place.
            lock.lock()
            let destination = partURLs[identifier]
            lock.unlock()
            if let destination, FileManager.default.fileExists(atPath: destination.path) {
                finish(identifier, .success(()))
            } else {
                finish(identifier, .failure(DownloadFailure.incompleteTransfer))
            }
            return
        }
        if (error as? URLError)?.code == .cancelled {
            finish(identifier, .failure(CancellationError()))
        } else {
            finish(identifier, .failure(error))
        }
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        lock.lock()
        let completion = sessionCompletion
        sessionCompletion = nil
        lock.unlock()
        completion?()
    }

    // MARK: - Internals

    private func storeSessionCompletion(_ completion: @escaping () -> Void) {
        lock.lock()
        let previous = sessionCompletion
        sessionCompletion = completion
        lock.unlock()
        previous?()
    }

    private func finish(_ identifier: Int, _ result: Result<Void, Error>) {
        lock.lock()
        let continuation = completions.removeValue(forKey: identifier)
        partURLs[identifier] = nil
        expectedStatuses[identifier] = nil
        progressHandlers[identifier] = nil
        lock.unlock()
        continuation?.resume(with: result)
    }

    private func createDirectory(for destination: URL) throws {
        try FileManager.default.createDirectory(
            at: destination.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
    }

    private struct Part: Sendable {
        let start: Int64
        let end: Int64
        let url: URL

        var length: Int64 { end - start + 1 }
    }

    private static func parts(for destination: URL, totalBytes: Int64) -> [Part] {
        let directory = destination.deletingLastPathComponent()
        let name = destination.lastPathComponent
        let chunk = chunkLength(for: totalBytes)
        var parts: [Part] = []
        var start: Int64 = 0
        var index = 0
        while start < totalBytes {
            let end = min(totalBytes - 1, start + chunk - 1)
            parts.append(Part(
                start: start,
                end: end,
                url: directory.appendingPathComponent("\(name).part-\(index)")
            ))
            start = end + 1
            index += 1
        }
        return parts
    }

    private static func assemble(_ parts: [URL], into destination: URL) throws {
        guard FileManager.default.createFile(atPath: destination.path, contents: nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        let output = try FileHandle(forWritingTo: destination)
        defer { try? output.close() }
        for part in parts {
            let input = try FileHandle(forReadingFrom: part)
            defer { try? input.close() }
            while let data = try input.read(upToCount: 1_048_576), !data.isEmpty {
                try output.write(contentsOf: data)
            }
            try? input.close()
        }
        try output.synchronize()
    }

    private final class ProgressCounter: @unchecked Sendable {
        private let lock = NSLock()
        private let total: Int64
        private let handler: @Sendable (Int64, Int64) -> Void
        private(set) var completed: Int64 = 0

        init(total: Int64, handler: @escaping @Sendable (Int64, Int64) -> Void) {
            self.total = total
            self.handler = handler
        }

        func add(_ bytes: Int64) {
            lock.lock()
            completed += bytes
            let value = completed
            lock.unlock()
            handler(value, total)
        }
    }
}
