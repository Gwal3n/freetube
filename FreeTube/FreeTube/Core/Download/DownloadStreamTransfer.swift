import Foundation
import OSLog

@available(iOS 17.0, *)
@MainActor
final class DownloadStreamTransfer {
    private let log = AppLog(subsystem: "com.leshko.freetube", category: "DownloadManager")

    func download(
        from url: URL,
        to destination: URL,
        client: DownloadClientIdentity?,
        sourceLabel: String,
        concurrency: Int = 32,
        onProgress: @escaping @Sendable (Int64, Int64) -> Void
    ) async throws {
        try? FileManager.default.removeItem(at: destination)
        var request = URLRequest(url: url)
        if let client {
            request.setValue(client.userAgent, forHTTPHeaderField: "User-Agent")
            request.setValue("https://www.youtube.com/", forHTTPHeaderField: "Referer")
            request.setValue("https://www.youtube.com", forHTTPHeaderField: "Origin")
        }

        let declaredLength = URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?.first(where: { $0.name == "clen" })?.value.flatMap(Int64.init)
        let startedAt = Date()

        let totalBytes: Int64?
        if let declaredLength {
            totalBytes = declaredLength
        } else {
            totalBytes = await RangedMediaDownloadService.probeTotalBytes(request: request)
        }
        var usedRanges = false
        if let totalBytes, totalBytes > 256 * 1024 {
            do {
                usedRanges = try await RangedMediaDownloadService.download(
                    request: request, to: destination, totalBytes: totalBytes,
                    concurrency: concurrency, onProgress: onProgress
                )
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                log.notice("[\(sourceLabel, privacy: .public)] range transfer failed; retrying as one request: \(String(describing: error), privacy: .public)")
                try? FileManager.default.removeItem(at: destination)
            }
        }

        let http: HTTPURLResponse?
        if usedRanges {
            http = nil
        } else {
            http = try await DirectFileDownloadService.download(
                request: request,
                to: destination,
                expectedSizeHint: declaredLength,
                onProgress: onProgress
            )
        }
        if let http, !(200..<300).contains(http.statusCode) {
            log.error("[\(sourceLabel, privacy: .public)] HTTP \(http.statusCode, privacy: .public) from \(url.host ?? "?", privacy: .public)\(url.path, privacy: .public)")
            if http.statusCode == 401 || http.statusCode == 403 {
                throw DownloadFailure.forbidden
            }
            throw DownloadFailure.unavailable
        }
        let expected = usedRanges ? (totalBytes ?? -1) : (http?.expectedContentLength ?? -1)
        let written = (try? FileManager.default.attributesOfItem(atPath: destination.path)[.size] as? NSNumber)?.int64Value ?? 0
        let seconds = Date().timeIntervalSince(startedAt)
        let rate = seconds > 0 ? Double(written) / seconds / 1_048_576 : 0
        log.info("[\(sourceLabel, privacy: .public)] wrote \(written, privacy: .public) bytes in \(String(format: "%.1f", seconds), privacy: .public)s (\(String(format: "%.2f", rate), privacy: .public) MB/s) mode=\(usedRanges ? "ranges" : "single", privacy: .public) to \(destination.lastPathComponent, privacy: .public)")

        guard written >= DownloadMediaFinalizer.minimumFileSize else {
            log.error("[\(sourceLabel, privacy: .public)] refusing undersized stream: wrote=\(written, privacy: .public) bytes")
            try? FileManager.default.removeItem(at: destination)
            throw DownloadFailure.incompleteTransfer
        }
        if expected > 0, written != expected {
            log.error("[\(sourceLabel, privacy: .public)] incomplete stream: wrote=\(written, privacy: .public) expected=\(expected, privacy: .public)")
            try? FileManager.default.removeItem(at: destination)
            throw DownloadFailure.incompleteTransfer
        }
    }
}
