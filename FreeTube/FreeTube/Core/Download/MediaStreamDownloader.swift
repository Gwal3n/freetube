import Foundation

/// Downloads one media stream the way NewPipe does: the file is split into fixed blocks, a few
/// connections fetch them with byte ranges, and each block is written at its offset in one file.
/// A failed block is retried on its own; blocks already written are never fetched again.
@available(iOS 17.0, *)
nonisolated enum MediaStreamDownloader {
    /// YouTube serves ranges of a few MB at full speed; larger requests are throttled.
    private static let blockSize: Int64 = 4 * 1_024 * 1_024
    private static let connections = 8
    private static let attemptsPerBlock = 5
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

        let blocks = stride(from: Int64(0), to: total, by: Int(blockSize)).map { start in
            start...(min(total, start + blockSize) - 1)
        }
        log.info("[\(label, privacy: .public)] \(total, privacy: .public) bytes in \(blocks.count, privacy: .public) blocks over \(connections, privacy: .public) connections")

        var written: Int64 = 0
        try await withThrowingTaskGroup(of: (Int64, Data).self) { group in
            var next = 0
            while next < min(connections, blocks.count) {
                let block = blocks[next]
                group.addTask { (block.lowerBound, try await fetch(block, request: request, session: session, label: label)) }
                next += 1
            }
            while let (offset, data) = try await group.next() {
                try handle.seek(toOffset: UInt64(offset))
                try handle.write(contentsOf: data)
                written += Int64(data.count)
                onProgress(written, total)
                if next < blocks.count {
                    let block = blocks[next]
                    group.addTask { (block.lowerBound, try await fetch(block, request: request, session: session, label: label)) }
                    next += 1
                }
            }
        }
        try handle.synchronize()
        guard written == total else { throw DownloadFailure.incompleteTransfer }
    }

    /// One block. Dropped connections, server errors and short bodies are retried with a growing
    /// pause; a refusal is not, since repeating it cannot succeed.
    private static func fetch(
        _ block: ClosedRange<Int64>,
        request: URLRequest,
        session: URLSession,
        label: String
    ) async throws -> Data {
        var ranged = request
        ranged.setValue("bytes=\(block.lowerBound)-\(block.upperBound)", forHTTPHeaderField: "Range")
        let expected = Int(block.upperBound - block.lowerBound + 1)
        var attempt = 0
        while true {
            attempt += 1
            var reason: String
            do {
                let (data, response) = try await session.data(for: ranged)
                let http = response as? HTTPURLResponse
                let status = http?.statusCode ?? -1
                if status == 206, data.count == expected { return data }
                reason = "HTTP \(status) bytes=\(data.count)/\(expected) Content-Range=\(http?.value(forHTTPHeaderField: "Content-Range") ?? "none")"
                if status == 401 || status == 403 {
                    log.error("[\(label, privacy: .public)] block at \(block.lowerBound, privacy: .public) refused: \(reason, privacy: .public)")
                    throw DownloadFailure.forbidden
                }
                if status != 206, status < 500 {
                    log.error("[\(label, privacy: .public)] block at \(block.lowerBound, privacy: .public) unusable: \(reason, privacy: .public)")
                    throw DownloadFailure.unavailable
                }
            } catch let failure as DownloadFailure {
                throw failure
            } catch {
                if Task.isCancelled { throw CancellationError() }
                let nsError = error as NSError
                reason = "\(nsError.domain)/\(nsError.code)"
            }
            guard attempt < attemptsPerBlock else {
                log.error("[\(label, privacy: .public)] block at \(block.lowerBound, privacy: .public) gave up after \(attempt, privacy: .public) attempts: \(reason, privacy: .public)")
                throw DownloadFailure.incompleteTransfer
            }
            log.notice("[\(label, privacy: .public)] block at \(block.lowerBound, privacy: .public) attempt \(attempt, privacy: .public) failed: \(reason, privacy: .public)")
            try await Task.sleep(for: .milliseconds(500 << (attempt - 1)))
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
}
