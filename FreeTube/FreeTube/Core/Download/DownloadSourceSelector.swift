import Foundation
import OSLog

/// Formats plus the client that produced their signed URLs (CDN requests need a matching UA).
@available(iOS 17.0, *)
struct FallbackDownloadSource: Sendable {
    let formats: [VideoFormat]
    let client: DownloadClientIdentity
}

@available(iOS 17.0, *)
@MainActor
final class DownloadSourceSelector {
    private let log = AppLog(subsystem: "com.leshko.freetube", category: "DownloadManager")

    /// Prefer TVHTML5's direct URLs, then use YouTubeKit's player-JS format extraction when
    /// cipher-protected URLs leave the first response without usable formats.
    func fallbackSource(videoID: String) async -> FallbackDownloadSource? {
        let service = VideoService()
        do {
            let info = try await service.fetchInfoViaTVHTML5(id: videoID)
            let usable = info.formats.filter { $0.url != nil }
            if !usable.isEmpty {
                log.info("[fallback] TVHTML5 returned \(info.formats.count, privacy: .public) formats, \(usable.count, privacy: .public) with URLs")
                return FallbackDownloadSource(formats: usable, client: .tvHTML5)
            }
            log.notice("[fallback] TVHTML5 returned \(info.formats.count, privacy: .public) formats but 0 with direct URLs (cipher-protected); trying player.js scrape")
        } catch {
            log.notice("[fallback] TVHTML5 fetch failed: \(String(describing: error), privacy: .public); trying player.js scrape")
        }
        do {
            let result = try await service.fetchInfoWithFormats(id: videoID)
            let usable = result.formats.filter { $0.url != nil }
            log.info("[fallback] fetchInfoWithFormats returned \(result.formats.count, privacy: .public) formats, \(usable.count, privacy: .public) with URLs client=web")
            guard !usable.isEmpty else { return nil }
            return FallbackDownloadSource(formats: usable, client: .web)
        } catch {
            log.error("[fallback] fetchInfoWithFormats failed: \(String(describing: error), privacy: .public)")
            return nil
        }
    }

    /// Downloads take direct streams, not HLS. An HLS download is hundreds of small segment
    /// requests (240 for a 11-minute video), and their per-request latency, not bandwidth, sets
    /// the speed; the same bytes over a ranged transfer arrive several times faster.
    func nativeSource(video: Video, quality: VideoQuality) async throws -> NativeStreamResult {
        let service = NativeStreamService()
        if !video.isLive {
            do {
                if quality == .audioOnly {
                    let source = try await service.resolveProgressive(video: video, quality: quality)
                    log.info("native-download[\(video.id, privacy: .public)] selected direct audio source")
                    return source
                }
                let source = try await service.resolvePaired(video: video, quality: quality)
                log.info("native-download[\(video.id, privacy: .public)] selected direct paired source")
                return source
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                let nsError = error as NSError
                log.notice("native-download[\(video.id, privacy: .public)] no direct source (\(nsError.domain, privacy: .public)/\(nsError.code, privacy: .public)); trying HLS")
            }
        }
        return try await service.resolve(video: video, quality: quality)
    }
}
