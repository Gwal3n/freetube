import Foundation

@available(iOS 17.0, *)
nonisolated enum RangedMediaDownloadService {
    private static let probeLength: Int64 = 64 * 1024
    private static let chunkLength: Int64 = 1024 * 1024
    private static let maximumConcurrentChunks = 32

    private enum RangeError: Error {
        case invalidResponse
    }

    static func probeTotalBytes(request: URLRequest) async -> Int64? {
        var ranged = request
        ranged.setValue("bytes=0-0", forHTTPHeaderField: "Range")
        ranged.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        let session = AnonymousURLSession.make { $0.urlCache = nil }
        defer { session.invalidateAndCancel() }
        guard let (_, response) = try? await session.data(for: ranged),
              let http = response as? HTTPURLResponse,
              http.statusCode == 206,
              let contentRange = http.value(forHTTPHeaderField: "Content-Range"),
              let total = contentRange.split(separator: "/").last.flatMap({ Int64($0) }),
              total > 0 else { return nil }
        return total
    }

    /// False, without a destination, when the server ignores Range.
    static func download(
        request: URLRequest,
        to destination: URL,
        totalBytes: Int64,
        concurrency: Int = maximumConcurrentChunks,
        onProgress: @escaping @Sendable (Int64, Int64) -> Void
    ) async throws -> Bool {
        guard totalBytes > probeLength else { return false }
        try Task.checkCancellation()

        let parallelChunks = max(1, min(32, concurrency))
        let session = AnonymousURLSession.make {
            $0.urlCache = nil
            $0.httpMaximumConnectionsPerHost = parallelChunks
        }
        defer { session.invalidateAndCancel() }

        let probeEnd = min(totalBytes - 1, probeLength - 1)
        guard let firstChunk = try await fetchRange(
            request: request, session: session, start: 0, end: probeEnd, totalBytes: totalBytes
        ) else { return false }

        try? FileManager.default.removeItem(at: destination)
        guard FileManager.default.createFile(atPath: destination.path, contents: nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        let handle = try FileHandle(forWritingTo: destination)
        defer { try? handle.close() }
        do {
            try handle.truncate(atOffset: UInt64(totalBytes))
            // Truncation moves the cursor to the end; the probe belongs at byte zero.
            try handle.seek(toOffset: 0)
            try handle.write(contentsOf: firstChunk)
            var completedBytes = Int64(firstChunk.count)
            onProgress(completedBytes, totalBytes)

            var ranges: [(start: Int64, end: Int64)] = []
            var start = probeEnd + 1
            while start < totalBytes {
                let end = min(totalBytes - 1, start + chunkLength - 1)
                ranges.append((start, end))
                start = end + 1
            }

            try await withThrowingTaskGroup(of: (Int64, Data).self) { group in
                for range in ranges.prefix(parallelChunks) {
                    group.addTask {
                        guard let data = try await fetchRange(
                            request: request, session: session,
                            start: range.start, end: range.end, totalBytes: totalBytes
                        ) else { throw RangeError.invalidResponse }
                        return (range.start, data)
                    }
                }
                var next = min(parallelChunks, ranges.count)
                while let (offset, data) = try await group.next() {
                    try Task.checkCancellation()
                    try handle.seek(toOffset: UInt64(offset))
                    try handle.write(contentsOf: data)
                    completedBytes += Int64(data.count)
                    onProgress(completedBytes, totalBytes)
                    if next < ranges.count {
                        let range = ranges[next]
                        next += 1
                        group.addTask {
                            guard let data = try await fetchRange(
                                request: request, session: session,
                                start: range.start, end: range.end, totalBytes: totalBytes
                            ) else { throw RangeError.invalidResponse }
                            return (range.start, data)
                        }
                    }
                }
            }
            guard completedBytes == totalBytes else { throw RangeError.invalidResponse }
            return true
        } catch {
            try? FileManager.default.removeItem(at: destination)
            throw error
        }
    }

    /// A 200 response means Range was ignored, and its data would corrupt the file.
    private static func fetchRange(
        request: URLRequest,
        session: URLSession,
        start: Int64,
        end: Int64,
        totalBytes: Int64
    ) async throws -> Data? {
        var ranged = request
        ranged.setValue("bytes=\(start)-\(end)", forHTTPHeaderField: "Range")
        ranged.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        var lastError: Error?
        for attempt in 1...3 {
            do {
                let (data, response) = try await session.data(for: ranged)
                try Task.checkCancellation()
                guard let http = response as? HTTPURLResponse,
                      http.statusCode == 206,
                      http.value(forHTTPHeaderField: "Content-Range") == "bytes \(start)-\(end)/\(totalBytes)",
                      data.count == Int(end - start + 1) else { return nil }
                return data
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                lastError = error
                if attempt < 3 {
                    try await Task.sleep(for: .milliseconds(250 * attempt))
                }
            }
        }
        throw lastError ?? RangeError.invalidResponse
    }
}
