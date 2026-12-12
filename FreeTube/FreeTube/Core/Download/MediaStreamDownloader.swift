import Foundation

/// Downloads one media stream the way NewPipe does: the file is split into fixed blocks, several
/// connections fetch them with byte ranges, and each block is written at its offset in one file.
/// A refused block waits and is requested again; blocks already written are never fetched again.
@available(iOS 17.0, *)
nonisolated enum MediaStreamDownloader {
    /// YouTube serves ranges of a few MB at full speed; larger requests are throttled.
    private static let blockSize: Int64 = 4 * 1_024 * 1_024
    private static let connections = 8
    private static let attemptsPerBlock = 5
    /// A block refused this often fails the download, so the caller resolves fresh URLs.
    private static let refusalsPerBlock = 6
    private static let log = AppLog(subsystem: "com.leshko.freetube", category: "DownloadTransfer")

    static func download(
        _ url: URL,
        to destination: URL,
        client: DownloadClientIdentity?,
        label: String,
        onProgress: @escaping @Sendable (Int64, Int64) -> Void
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
        onProgress: @escaping @Sendable (Int64, Int64) -> Void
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
        try await withThrowingTaskGroup(of: BlockResult.self) { group in
            var inFlight = 0
            while !queue.isEmpty || inFlight > 0 {
                while inFlight < connections, !queue.isEmpty {
                    let block = queue.removeFirst()
                    group.addTask {
                        try await fetch(block, request: request, session: session, pause: pause, label: label)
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
                    onProgress(written, total)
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

    /// One block. A refusal returns to the caller, which requeues the block after the shared pause.
    /// Dropped connections and short bodies are retried here with a growing wait.
    private static func fetch(
        _ block: ClosedRange<Int64>,
        request: URLRequest,
        session: URLSession,
        pause: RefusalPause,
        label: String
    ) async throws -> BlockResult {
        var ranged = request
        ranged.setValue("bytes=\(block.lowerBound)-\(block.upperBound)", forHTTPHeaderField: "Range")
        let expected = Int(block.upperBound - block.lowerBound + 1)
        for attempt in 1...attemptsPerBlock {
            try await pause.waitIfPaused()
            switch try await send(ranged, expected: expected, session: session) {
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

    private static func send(_ request: URLRequest, expected: Int, session: URLSession) async throws -> Attempt {
        do {
            let (data, response) = try await session.data(for: request)
            let http = response as? HTTPURLResponse
            let status = http?.statusCode ?? -1
            if status == 206, data.count == expected {
                return .data(data)
            }
            let reason = "HTTP \(status) bytes=\(data.count)/\(expected) Content-Range=\(http?.value(forHTTPHeaderField: "Content-Range") ?? "none")"
            if status == 401 || status == 403 {
                return .refused(reason)
            }
            // A 200 means the server ignored the range; any other non-partial answer will not change on retry.
            if status != 206, status >= 200, status < 500 {
                throw DownloadFailure.unavailable
            }
            return .failed(reason)
        } catch let failure as DownloadFailure {
            throw failure
        } catch {
            if Task.isCancelled { throw CancellationError() }
            let nsError = error as NSError
            return .failed("\(nsError.domain)/\(nsError.code)")
        }
    }

    // MARK: - Unknown size

    private static func downloadWhole(_ request: URLRequest, session: URLSession, to destination: URL) async throws {
        let (temporary, response) = try await session.download(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? -1
        guard (200..<300).contains(status) else {
            try? FileManager.default.removeItem(at: temporary)
            throw status == 401 || status == 403 ? DownloadFailure.forbidden : DownloadFailure.unavailable
        }
        try FileManager.default.moveItem(at: temporary, to: destination)
    }

    /// Signed stream URLs carry their size as `clen`, which saves a probe request.
    private static func declaredLength(of url: URL) -> Int64? {
        URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?.first { $0.name == "clen" }?.value.flatMap(Int64.init)
    }

    /// The parts of the URL that decide which client and mode the CDN expects. Signatures are not logged.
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

private enum Attempt: Sendable {
    case data(Data)
    case refused(String)
    case failed(String)
}

/// Holds every block request while the CDN is refusing, so a burst is not repeated at once.
/// Each refusal extends the pause, up to 60 seconds.
nonisolated private final class RefusalPause: @unchecked Sendable {
    private let lock = NSLock()
    private var until = Date.distantPast
    private var refusals = 0

    /// Records a refusal and returns how many have happened in this download.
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
