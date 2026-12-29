import Foundation

/// One real transfer report: bytes received of the file's length, the throughput of the last few
/// seconds, and the time left at that rate.
struct DownloadTransferProgress: Sendable {
    let delivered: Int64
    let total: Int64
    let bytesPerSecond: Double
    let secondsRemaining: Double?
}

/// Builds the anonymous CDN request and hands the transfer to the background session.
@available(iOS 17.0, *)
nonisolated enum MediaStreamDownloader {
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
        if client != nil || DownloadClientIdentity.inferred(from: url) != nil {
            request.setValue("https://www.youtube.com/", forHTTPHeaderField: "Referer")
            request.setValue("https://www.youtube.com", forHTTPHeaderField: "Origin")
        }
        if let resolvedClient = client ?? DownloadClientIdentity.inferred(from: url) {
            request.setValue(resolvedClient.userAgent, forHTTPHeaderField: "User-Agent")
        }
        logStreamShape(url, label: label)
        try await BackgroundTransferService.shared.download(
            request: request,
            to: destination,
            label: label,
            onProgress: onProgress
        )
    }

    /// URL parts that pick the CDN client and mode; signatures are never logged.
    private static func logStreamShape(_ url: URL, label: String) {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String { items.first { $0.name == name }?.value ?? "-" }
        log.info("[\(label, privacy: .public)] c=\(value("c"), privacy: .public) ratebypass=\(value("ratebypass"), privacy: .public) itag=\(value("itag"), privacy: .public) params=\(items.map(\.name).joined(separator: ","), privacy: .public)")
    }
}
