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
    private var transfers: [Int: Transfer] = [:]
    private var completions: [Int: CheckedContinuation<Void, Error>] = [:]
    private var sessionCompletion: (() -> Void)?
    private var session: URLSession!

    /// What one task does with the bytes it receives: the file they belong to, the status the
    /// response must carry, and whether they continue a file the CDN already stopped short of.
    private struct Transfer: Sendable {
        let destination: URL
        let expectedStatus: Int?
        let appending: Bool
        let progressOffset: Int64
        let progressTotal: Int64
        let onProgress: @Sendable (Int64, Int64) -> Void
    }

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

    /// One request into `destination`. The CDN ends some responses early, so with a known size the
    /// missing tail is requested from the byte already on disk instead of failing the download.
    func download(
        request: URLRequest,
        to destination: URL,
        expectedBytes: Int64? = nil,
        onProgress: @escaping @Sendable (Int64, Int64) -> Void
    ) async throws {
        try? FileManager.default.removeItem(at: destination)
        try createDirectory(for: destination)
        var received: Int64 = 0
        var failures = 0
        repeat {
            var ranged = request
            ranged.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
            if received > 0 {
                ranged.setValue("bytes=\(received)-", forHTTPHeaderField: "Range")
            }
            do {
                _ = try await transfer(
                    ranged,
                    to: destination,
                    expecting: received > 0 ? 206 : nil,
                    appending: received > 0,
                    progressOffset: received,
                    progressTotal: expectedBytes ?? -1,
                    onProgress: onProgress
                )
            } catch is CancellationError {
                throw CancellationError()
            } catch let failure as DownloadFailure where failure == .forbidden {
                throw failure
            } catch {
                // A dropped connection resumes from the bytes already on disk, not from zero.
                failures += 1
                if failures > 3 { throw error }
                continue
            }
            failures = 0
            let written = Self.fileSize(at: destination)
            guard written > received else {
                throw DownloadFailure.incompleteTransfer
            }
            received = written
        } while expectedBytes.map { received < $0 } ?? false
        if let expectedBytes, received != expectedBytes {
            throw DownloadFailure.incompleteTransfer
        }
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

    /// The part's bytes. A response that ends early or adds nothing is retried from the bytes already
    /// on disk, with a growing pause. Only repeated failure fails the part, so one slow part does not
    /// cancel the other parts.
    private func downloadPart(_ part: Part, request: URLRequest) async throws -> Int64 {
        var received: Int64 = 0
        var failures = 0
        while received < part.length {
            var ranged = request
            ranged.setValue("bytes=\(part.start + received)-\(part.end)", forHTTPHeaderField: "Range")
            ranged.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
            do {
                _ = try await transfer(
                    ranged,
                    to: part.url,
                    expecting: 206,
                    appending: received > 0,
                    progressOffset: 0,
                    progressTotal: -1,
                    onProgress: { _, _ in }
                )
                let written = Self.fileSize(at: part.url)
                if written > received {
                    received = written
                    failures = 0
                    continue
                }
                log.notice("[\(part.url.lastPathComponent, privacy: .public)] no new bytes at \(received, privacy: .public) of \(part.length, privacy: .public)")
            } catch is CancellationError {
                throw CancellationError()
            } catch let failure as DownloadFailure where failure == .forbidden {
                throw failure
            } catch {
                log.notice("[\(part.url.lastPathComponent, privacy: .public)] attempt failed at \(received, privacy: .public) of \(part.length, privacy: .public): \(error, privacy: .public)")
            }
            failures += 1
            if failures > 10 { throw DownloadFailure.incompleteTransfer }
            try await Task.sleep(for: .milliseconds(min(4000, 500 * failures)))
        }
        return received
    }

    private func transfer(
        _ request: URLRequest,
        to destination: URL,
        expecting expectedStatus: Int?,
        appending: Bool,
        progressOffset: Int64,
        progressTotal: Int64,
        onProgress: @escaping @Sendable (Int64, Int64) -> Void
    ) async throws -> HTTPURLResponse {
        try Task.checkCancellation()
        try createDirectory(for: destination)
        let task = session.downloadTask(with: request)
        let identifier = task.taskIdentifier
        lock.lock()
        transfers[identifier] = Transfer(
            destination: destination,
            expectedStatus: expectedStatus,
            appending: appending,
            progressOffset: progressOffset,
            progressTotal: progressTotal,
            onProgress: onProgress
        )
        lock.unlock()

        try await waitForCompletion(of: task, identifier: identifier)

        guard let response = task.response as? HTTPURLResponse else {
            throw DownloadFailure.unavailable
        }
        guard expectedStatus == nil || response.statusCode == expectedStatus else {
            let contentRange = response.value(forHTTPHeaderField: "Content-Range") ?? "none"
            log.notice("[\(destination.lastPathComponent, privacy: .public)] expected HTTP \(String(describing: expectedStatus), privacy: .public), got \(response.statusCode, privacy: .public) Content-Range=\(contentRange, privacy: .public)")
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
        let transfer = transfers[identifier]
        lock.unlock()

        guard let transfer else { return }
        let destination = transfer.destination
        guard let response = downloadTask.response as? HTTPURLResponse else {
            finish(identifier, .failure(DownloadFailure.unavailable))
            return
        }
        let status = response.statusCode
        let expectedStatus = transfer.expectedStatus
        guard (200..<300).contains(status), expectedStatus == nil || status == expectedStatus else {
            let failure: DownloadFailure = status == 401 || status == 403 ? .forbidden : .unavailable
            log.error("transfer failed HTTP \(status, privacy: .public) for \(destination.lastPathComponent, privacy: .public)")
            finish(identifier, .failure(failure))
            return
        }
        do {
            // The temporary file is only valid inside this callback.
            if transfer.appending {
                try Self.append(location, to: destination)
            } else {
                try? FileManager.default.removeItem(at: destination)
                try FileManager.default.moveItem(at: location, to: destination)
            }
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
        let transfer = transfers[downloadTask.taskIdentifier]
        lock.unlock()
        guard let transfer else { return }
        let total = transfer.progressTotal > 0 ? transfer.progressTotal : totalBytesExpectedToWrite
        transfer.onProgress(transfer.progressOffset + totalBytesWritten, total)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let identifier = task.taskIdentifier
        guard let error else {
            // Success: `didFinishDownloadingTo` has already written the bytes into place.
            lock.lock()
            let destination = transfers[identifier]?.destination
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
        transfers[identifier] = nil
        lock.unlock()
        continuation?.resume(with: result)
    }

    /// Joins the response's temporary file onto a file the CDN stopped short of.
    private static func append(_ source: URL, to destination: URL) throws {
        let output = try FileHandle(forWritingTo: destination)
        defer { try? output.close() }
        try output.seekToEnd()
        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        while let chunk = try input.read(upToCount: 1_048_576), !chunk.isEmpty {
            try output.write(contentsOf: chunk)
        }
    }

    private static func fileSize(at url: URL) -> Int64 {
        ((try? FileManager.default.attributesOfItem(atPath: url.path)[.size]) as? NSNumber)?.int64Value ?? 0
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
