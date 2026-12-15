import Foundation

/// NewPipe-style ranged block download; written blocks are never fetched again.
@available(iOS 17.0, *)
nonisolated enum MediaStreamDownloader {
    /// Above a few MB YouTube throttles the range.
    private static let blockSize: Int64 = 4 * 1_024 * 1_024
    private static let connections = 8
    private static let attemptsPerBlock = 5
    private static let refusalsPerBlock = 6
    private static let log = AppLog(subsystem: "com.leshko.freetube", category: "DownloadTransfer")

    static func download(
        _ url: URL,
        to destination: URL,
        client: DownloadClientIdentity?,
        label: String,
        onProgress: @escaping @Sendable (DownloadTransferProgress) -> Void
    ) async throws {
        var request = URLRequest(url: url)
        request.timeoutInterval = 30
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        if let client {
            request.setValue(client.userAgent, forHTTPHeaderField: "User-Agent")
            request.setValue("https://www.youtube.com/", forHTTPHeaderField: "Referer")
            request.setValue("https://www.youtube.com", forHTTPHeaderField: "Origin")
        }
        let session = AnonymousURLSession.make {
            $0.urlCache = nil
            $0.httpMaximumConnectionsPerHost = connections
            $0.timeoutIntervalForRequest = 30
        }
        defer { session.invalidateAndCancel() }

        logStreamShape(url, label: label)
        let startedAt = Date()
        try? FileManager.default.removeItem(at: destination)
        do {
            var total = declaredLength(of: url)
            if total == nil {
                total = await RangedMediaDownloadService.probeTotalBytes(request: request)
            }
            if let total {
                try await downloadBlocks(request, session: session, total: total, to: destination, label: label, onProgress: onProgress)
            } else {
                log.notice("[\(label, privacy: .public)] size unknown; downloading as one request")
                try await downloadWhole(request, session: session, to: destination)
            }
        } catch {
            try? FileManager.default.removeItem(at: destination)
            if Task.isCancelled { throw CancellationError() }
            throw error
        }

        let bytes = (try? FileManager.default.attributesOfItem(atPath: destination.path)[.size] as? NSNumber)?.int64Value ?? 0
        let seconds = Date().timeIntervalSince(startedAt)
        let rate = seconds > 0 ? Double(bytes) / seconds / 1_048_576 : 0
        log.info("[\(label, privacy: .public)] wrote \(bytes, privacy: .public) bytes in \(String(format: "%.1f", seconds), privacy: .public)s (\(String(format: "%.2f", rate), privacy: .public) MB/s)")
    }

    // MARK: - Blocks

    private static func downloadBlocks(
        _ request: URLRequest,
        session: URLSession,
        total: Int64,
        to destination: URL,
        label: String,
        onProgress: @escaping @Sendable (DownloadTransferProgress) -> Void
    ) async throws {
        guard FileManager.default.createFile(atPath: destination.path, contents: nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        let handle = try FileHandle(forWritingTo: destination)
        defer { try? handle.close() }
        try handle.truncate(atOffset: UInt64(total))

        var queue = stride(from: Int64(0), to: total, by: Int(blockSize)).map { start in
            start...(min(total, start + blockSize) - 1)
        }
        log.info("[\(label, privacy: .public)] \(total, privacy: .public) bytes in \(queue.count, privacy: .public) blocks over \(connections, privacy: .public) connections")

        let pause = RefusalPause()
        var refusals: [Int64: Int] = [:]
        var written: Int64 = 0
        let meter = TransferMeter(total: total, emit: onProgress)
        try await withThrowingTaskGroup(of: BlockResult.self) { group in
            var inFlight = 0
            while !queue.isEmpty || inFlight > 0 {
                while inFlight < connections, !queue.isEmpty {
                    let block = queue.removeFirst()
                    group.addTask {
                        try await fetch(
                            block, request: request, session: session,
                            pause: pause, meter: meter, label: label
                        )
                    }
                    inFlight += 1
                }
                guard let result = try await group.next() else { break }
                inFlight -= 1
                switch result {
                case .data(let offset, let data):
                    try handle.seek(toOffset: UInt64(offset))
                    try handle.write(contentsOf: data)
                    written += Int64(data.count)
                    meter.complete(block: offset, bytes: data.count)
                case .refused(let block):
                    let count = (refusals[block.lowerBound] ?? 0) + 1
                    refusals[block.lowerBound] = count
                    if count > refusalsPerBlock { throw DownloadFailure.forbidden }
                    queue.append(block)
                }
            }
        }
        try handle.synchronize()
        guard written == total else { throw DownloadFailure.incompleteTransfer }
    }

    private static func fetch(
        _ block: ClosedRange<Int64>,
        request: URLRequest,
        session: URLSession,
        pause: RefusalPause,
        meter: TransferMeter,
        label: String
    ) async throws -> BlockResult {
        var ranged = request
        ranged.setValue("bytes=\(block.lowerBound)-\(block.upperBound)", forHTTPHeaderField: "Range")
        let expected = Int(block.upperBound - block.lowerBound + 1)
        for attempt in 1...attemptsPerBlock {
            try await pause.waitIfPaused()
            let report: @Sendable (Int) -> Void = { bytes in
                meter.receive(block: block.lowerBound, bytes: bytes)
            }
            switch try await send(ranged, expected: expected, session: session, report: report) {
            case .data(let data):
                return .data(block.lowerBound, data)
            case .refused(let reason):
                let count = pause.noteRefusal()
                log.notice("[\(label, privacy: .public)] block at \(block.lowerBound, privacy: .public) refused (\(count, privacy: .public) so far): \(reason, privacy: .public)")
                return .refused(block)
            case .failed(let reason):
                log.notice("[\(label, privacy: .public)] block at \(block.lowerBound, privacy: .public) attempt \(attempt, privacy: .public) failed: \(reason, privacy: .public)")
                if attempt < attemptsPerBlock {
                    try await Task.sleep(for: .milliseconds(500 << (attempt - 1)))
                }
            }
        }
        log.error("[\(label, privacy: .public)] block at \(block.lowerBound, privacy: .public) gave up after \(attemptsPerBlock, privacy: .public) attempts")
        throw DownloadFailure.incompleteTransfer
    }

    /// One ranged request; task progress moves the bar inside a block.
    private static func send(
        _ request: URLRequest,
        expected: Int,
        session: URLSession,
        report: @escaping @Sendable (Int) -> Void
    ) async throws -> Attempt {
        let answer = PendingResponse()
        let task = session.dataTask(with: request) { data, response, error in
            answer.finish(data: data, response: response as? HTTPURLResponse, error: error)
        }
        let observation = task.progress.observe(\.fractionCompleted, options: [.new]) { progress, _ in
            report(Int((progress.fractionCompleted * Double(expected)).rounded()))
        }
        defer { observation.invalidate() }

        let result = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                answer.start(continuation)
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
        if let error = result.error {
            if Task.isCancelled { throw CancellationError() }
            let nsError = error as NSError
            return .failed("\(nsError.domain)/\(nsError.code)")
        }
        let data = result.data ?? Data()
        let http = result.response
        let status = http?.statusCode ?? -1
        if status == 206, data.count == expected {
            return .data(data)
        }
        let reason = "HTTP \(status) bytes=\(data.count)/\(expected) Content-Range=\(http?.value(forHTTPHeaderField: "Content-Range") ?? "none")"
        if status == 401 || status == 403 {
            return .refused(reason)
        }
        // A 200 means the server ignored the range; other 4xx/5xx will not change on retry.
        if status != 206, status >= 200, status < 500 {
            throw DownloadFailure.unavailable
        }
        return .failed(reason)
    }

    private static func downloadWhole(_ request: URLRequest, session: URLSession, to destination: URL) async throws {
        let (temporary, response) = try await session.download(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? -1
        guard (200..<300).contains(status) else {
            try? FileManager.default.removeItem(at: temporary)
            throw status == 401 || status == 403 ? DownloadFailure.forbidden : DownloadFailure.unavailable
        }
        try FileManager.default.moveItem(at: temporary, to: destination)
    }

    /// Signed URLs carry their size as `clen`, saving a probe.
    private static func declaredLength(of url: URL) -> Int64? {
        URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?.first { $0.name == "clen" }?.value.flatMap(Int64.init)
    }

    /// URL parts that pick the CDN client and mode; signatures are never logged.
    private static func logStreamShape(_ url: URL, label: String) {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String { items.first { $0.name == name }?.value ?? "-" }
        log.info("[\(label, privacy: .public)] c=\(value("c"), privacy: .public) ratebypass=\(value("ratebypass"), privacy: .public) itag=\(value("itag"), privacy: .public) params=\(items.map(\.name).joined(separator: ","), privacy: .public)")
    }
}

private enum BlockResult: Sendable {
    case data(Int64, Data)
    case refused(ClosedRange<Int64>)
}

/// One real transfer report: bytes received of the file's length, the throughput of the last few
/// seconds, and the time left at that rate.
struct DownloadTransferProgress: Sendable {
    let delivered: Int64
    let total: Int64
    let bytesPerSecond: Double
    let secondsRemaining: Double?
}

/// Byte progress for one file; throttled so the UI updates a few times a second.
nonisolated private final class TransferMeter: @unchecked Sendable {
    private static let reportInterval: TimeInterval = 0.2
    private static let window: TimeInterval = 5
    private let lock = NSLock()
    private let total: Int64
    private let emit: @Sendable (DownloadTransferProgress) -> Void
    private var written: Int64 = 0
    private var partial: [Int64: Int] = [:]
    private var samples: [(time: Date, delivered: Int64)] = []
    private var lastReport = Date.distantPast

    init(total: Int64, emit: @escaping @Sendable (DownloadTransferProgress) -> Void) {
        self.total = total
        self.emit = emit
    }

    func receive(block: Int64, bytes: Int) {
        lock.lock()
        partial[block] = max(partial[block] ?? 0, bytes)
        let snapshot = takeSnapshotLocked()
        lock.unlock()
        if let snapshot { emit(snapshot) }
    }

    func complete(block: Int64, bytes: Int) {
        lock.lock()
        partial[block] = nil
        written += Int64(bytes)
        let snapshot = takeSnapshotLocked()
        lock.unlock()
        if let snapshot { emit(snapshot) }
    }

    private func takeSnapshotLocked() -> DownloadTransferProgress? {
        let now = Date()
        guard now.timeIntervalSince(lastReport) >= Self.reportInterval else { return nil }
        lastReport = now
        let delivered = written + Int64(partial.values.reduce(0, +))
        samples.append((time: now, delivered: delivered))
        while let first = samples.first, now.timeIntervalSince(first.time) > Self.window {
            samples.removeFirst()
        }
        var bytesPerSecond: Double = 0
        var secondsRemaining: Double?
        if let first = samples.first, samples.count > 1 {
            let seconds = now.timeIntervalSince(first.time)
            if seconds > 0.25 {
                bytesPerSecond = Double(delivered - first.delivered) / seconds
                if bytesPerSecond > 0 { secondsRemaining = Double(total - delivered) / bytesPerSecond }
            }
        }
        return DownloadTransferProgress(
            delivered: delivered,
            total: total,
            bytesPerSecond: bytesPerSecond,
            secondsRemaining: secondsRemaining
        )
    }
}

/// Holds a data task's answer until its waiter asks; the task starts after the waiter is stored.
nonisolated private final class PendingResponse: @unchecked Sendable {
    struct Answer {
        let data: Data?
        let response: HTTPURLResponse?
        let error: Error?
    }

    private let lock = NSLock()
    private var continuation: CheckedContinuation<Answer, Never>?
    private var answer: Answer?

    func start(_ continuation: CheckedContinuation<Answer, Never>) {
        lock.lock()
        if let answer {
            lock.unlock()
            continuation.resume(returning: answer)
            return
        }
        self.continuation = continuation
        lock.unlock()
    }

    func finish(data: Data?, response: HTTPURLResponse?, error: Error?) {
        let answer = Answer(data: data, response: response, error: error)
        lock.lock()
        let continuation = self.continuation
        self.continuation = nil
        if continuation == nil { self.answer = answer }
        lock.unlock()
        continuation?.resume(returning: answer)
    }
}

private enum Attempt: Sendable {
    case data(Data)
    case refused(String)
    case failed(String)
}

/// Holds every block request while the CDN refuses; each refusal extends the pause, up to 60 s.
nonisolated private final class RefusalPause: @unchecked Sendable {
    private let lock = NSLock()
    private var until = Date.distantPast
    private var refusals = 0

    func noteRefusal() -> Int {
        lock.lock()
        defer { lock.unlock() }
        refusals += 1
        until = max(until, Date().addingTimeInterval(Double(min(60, 5 * refusals))))
        return refusals
    }

    func waitIfPaused() async throws {
        lock.lock()
        let remaining = until.timeIntervalSinceNow
        lock.unlock()
        if remaining > 0 {
            try await Task.sleep(for: .milliseconds(Int(remaining * 1_000)))
        }
    }
}
