import Foundation
import Observation

/// Best-effort sizes for the download picker, read from the same extractor the download uses.
@available(iOS 17.0, *)
@MainActor
@Observable
final class DownloadOptionsViewModel {
    private(set) var estimatedBytes: [VideoQuality: Int64] = [:]
    private(set) var isLoading = false
    private(set) var hasLoaded = false

    @ObservationIgnored private let nativeStreams: any NativeStreamServicing
    private static let log = AppLog(subsystem: "com.leshko.freetube", category: "Downloads")

    init(nativeStreams: (any NativeStreamServicing)? = nil) {
        self.nativeStreams = nativeStreams ?? NativeStreamService()
    }

    static func prefetch(for video: Video) {
        guard Self.cache[video.id] == nil else { return }
        _ = Self.startFetch(video, nativeStreams: NativeStreamService())
    }

    func loadEstimates(for video: Video) async {
        if let cached = Self.cache[video.id] {
            estimatedBytes = cached
            hasLoaded = true
            return
        }
        isLoading = true
        defer {
            isLoading = false
            hasLoaded = true
        }
        await Self.startFetch(video, nativeStreams: nativeStreams).value
        if let cached = Self.cache[video.id] {
            estimatedBytes = cached
        }
        Self.log.info("Size estimates for \(video.id, privacy: .public): \(estimatedBytes.count, privacy: .public) qualities")
    }

    @discardableResult
    private static func startFetch(
        _ video: Video,
        nativeStreams: any NativeStreamServicing
    ) -> Task<Void, Never> {
        if let existing = inFlight[video.id] { return existing }
        let task = Task { @MainActor in
            defer { inFlight[video.id] = nil }
            var sizes = await nativeStreams.estimatedSizes(for: video)
            if sizes.isEmpty, !Task.isCancelled {
                sizes = await fallbackEstimates(for: video)
            }
            guard !sizes.isEmpty, !Task.isCancelled else { return }
            cache[video.id] = sizes
        }
        inFlight[video.id] = task
        return task
    }

    private static func fallbackEstimates(for video: Video) async -> [VideoQuality: Int64] {
        guard let source = await DownloadSourceSelector().fallbackSource(videoID: video.id) else { return [:] }
        let audio = DownloadFormatPolicy.pickBestAudioOnly(formats: source.formats)
        var selected: [VideoQuality: [VideoFormat]] = [:]
        if let audio, audio.mimeType.lowercased().contains("mp4") || audio.mimeType.lowercased().contains("m4a") {
            selected[.audioOnly] = [audio]
        }
        for quality in VideoQuality.allCases where quality != .audioOnly {
            let height = DownloadFormatPolicy.targetHeight(for: quality)
            if let progressive = DownloadFormatPolicy.pickBestProgressive(formats: source.formats, maxHeight: height) {
                selected[quality] = [progressive]
            } else if let video = DownloadFormatPolicy.pickBestVideoOnly(formats: source.formats, maxHeight: height),
                      let audio {
                selected[quality] = [video, audio]
            }
        }

        let formats = Dictionary(selected.values.flatMap { $0 }.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let client = source.client
        let duration = video.duration
        let bytes = await withTaskGroup(of: (String, Int64?).self, returning: [String: Int64].self) { group in
            for format in formats.values {
                group.addTask {
                    guard let url = format.url else { return (format.id, nil) }
                    if let size = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                        .queryItems?.first(where: { $0.name == "clen" })?.value.flatMap(Int64.init), size > 0 {
                        return (format.id, size)
                    }
                    var request = URLRequest(url: url)
                    request.timeoutInterval = 10
                    request.setValue(client.userAgent, forHTTPHeaderField: "User-Agent")
                    request.setValue("https://www.youtube.com/", forHTTPHeaderField: "Referer")
                    request.setValue("https://www.youtube.com", forHTTPHeaderField: "Origin")
                    if let size = await RangedMediaDownloadService.probeTotalBytes(request: request) {
                        return (format.id, size)
                    }
                    guard let bitrate = format.bitrate, bitrate > 0,
                          let duration, duration.isFinite, duration > 0 else { return (format.id, nil) }
                    let estimate = Double(bitrate) * duration / 8
                    guard estimate.isFinite, estimate > 0, estimate < Double(Int64.max) else { return (format.id, nil) }
                    return (format.id, Int64(estimate))
                }
            }
            var results: [String: Int64] = [:]
            for await (id, size) in group {
                if let size { results[id] = size }
            }
            return results
        }
        var estimates: [VideoQuality: Int64] = [:]
        for (quality, formats) in selected {
            var total: Int64 = 0
            var complete = true
            for format in formats {
                guard let size = bytes[format.id] else { complete = false; break }
                let (sum, overflow) = total.addingReportingOverflow(size)
                guard !overflow else { complete = false; break }
                total = sum
            }
            if complete { estimates[quality] = total }
        }
        return estimates
    }

    @ObservationIgnored private static var cache: [String: [VideoQuality: Int64]] = [:]
    @ObservationIgnored private static var inFlight: [String: Task<Void, Never>] = [:]
}
