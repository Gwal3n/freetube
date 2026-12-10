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
        var request = URLRequest(url: url)
        request.timeoutInterval = 30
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
                try await BackgroundTransferService.shared.downloadRanges(
                    request: request,
                    to: destination,
                    totalBytes: totalBytes,
                    concurrency: concurrency,
                    onProgress: onProgress
                )
                usedRanges = true
            } catch is CancellationError {
                throw CancellationError()
            } catch let failure as DownloadFailure where failure == .forbidden {
                throw failure
            } catch {
                log.notice("[\(sourceLabel, privacy: .public)] range transfer failed; retrying as one request: \(error, privacy: .public)")
                try? FileManager.default.removeItem(at: destination)
            }
        }

        if !usedRanges {
            try await BackgroundTransferService.shared.download(
                request: request,
                to: destination,
                expectedBytes: totalBytes,
                onProgress: onProgress
            )
        }

        let expected = totalBytes ?? -1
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
