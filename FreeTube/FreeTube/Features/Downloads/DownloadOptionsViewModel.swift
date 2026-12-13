import Foundation
import Observation

/// Best-effort sizes for the download picker. Metadata only — never resolves or stores stream URLs.
@available(iOS 17.0, *)
@MainActor
@Observable
final class DownloadOptionsViewModel {
    private(set) var estimatedBytes: [VideoQuality: Int64] = [:]
    private(set) var isLoading = false
    private(set) var hasLoaded = false

    @ObservationIgnored private let videoService: any VideoServicing
    private static let log = AppLog(subsystem: "com.leshko.freetube", category: "Downloads")

    init(videoService: (any VideoServicing)? = nil) {
        self.videoService = videoService ?? VideoService()
    }

    static func prefetch(for video: Video) {
        guard Self.cache[video.id] == nil else { return }
        _ = Self.startFetch(video, videoService: VideoService())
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
        await Self.startFetch(video, videoService: videoService).value
        if let cached = Self.cache[video.id] {
            estimatedBytes = cached
        }
        Self.log.info("Size estimates for \(video.id, privacy: .public): \(estimatedBytes.count, privacy: .public) qualities")
    }

    @discardableResult
    private static func startFetch(
        _ video: Video,
        videoService: any VideoServicing
    ) -> Task<Void, Never> {
        if let existing = inFlight[video.id] { return existing }
        let task = Task { @MainActor in
            defer { inFlight[video.id] = nil }
            guard let entry = await fetchEstimates(for: video, videoService: videoService) else { return }
            cache[video.id] = entry
        }
        inFlight[video.id] = task
        return task
    }

    private static func fetchEstimates(
        for video: Video,
        videoService: any VideoServicing
    ) async -> [VideoQuality: Int64]? {
        var info = try? await videoService.fetchInfo(id: video.id)
        if info?.formats.isEmpty != false, !Task.isCancelled {
            // The iOS client can answer without formats; the embedded client still lists them.
            info = try? await videoService.fetchInfoViaTVHTML5(id: video.id)
        }
        guard let info, !Task.isCancelled else { return nil }
        let duration = video.duration ?? info.video.duration

        var bytes: [VideoQuality: Int64] = [:]

        let audio = info.formats
            .filter(\.isAudioOnly)
            .max { ($0.bitrate ?? 0) < ($1.bitrate ?? 0) }
        let audioBytes = audio.flatMap { size(of: $0, duration: duration) }
        if let audioBytes {
            bytes[.audioOnly] = audioBytes
        }

        let videos = info.formats.filter { $0.isVideoOnly && $0.height != nil }
        let combined = info.formats.filter { $0.containsBothTracks && $0.height != nil }
        for quality in VideoQuality.allCases where quality != .audioOnly {
            guard let cap = quality.heightCap else { continue }
            let withinCap = videos.filter { ($0.height ?? .max) <= cap }
            if let selected = withinCap.max(by: {
                if ($0.height ?? 0) != ($1.height ?? 0) { return ($0.height ?? 0) < ($1.height ?? 0) }
                return (size(of: $0, duration: duration) ?? 0) < (size(of: $1, duration: duration) ?? 0)
            }), let videoBytes = size(of: selected, duration: duration) {
                bytes[quality] = videoBytes + (audioBytes ?? 0)
                continue
            }
            // A muxed stream is the download's fallback when no adaptive pair is offered.
            let withinCombinedCap = combined.filter { ($0.height ?? .max) <= cap }
            if let selected = withinCombinedCap.max(by: {
                if ($0.height ?? 0) != ($1.height ?? 0) { return ($0.height ?? 0) < ($1.height ?? 0) }
                return (size(of: $0, duration: duration) ?? 0) < (size(of: $1, duration: duration) ?? 0)
            }), let size = size(of: selected, duration: duration) {
                bytes[quality] = size
            }
        }

        return bytes
    }

    /// Signed stream URLs carry their byte count as `clen`; the bitrate is the fallback.
    private static func size(of format: VideoFormat, duration: TimeInterval?) -> Int64? {
        if let declared = declaredBytes(of: format.url) {
            return declared
        }
        guard let bitrate = format.bitrate, bitrate > 0,
              let duration, duration.isFinite, duration > 0 else { return nil }
        let value = Double(bitrate) * duration / 8
        guard value.isFinite, value > 0, value < Double(Int64.max) else { return nil }
        return Int64(value)
    }

    private static func declaredBytes(of url: URL?) -> Int64? {
        guard let url else { return nil }
        return URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?.first { $0.name == "clen" }?.value.flatMap(Int64.init)
    }

    @ObservationIgnored private static var cache: [String: [VideoQuality: Int64]] = [:]
    @ObservationIgnored private static var inFlight: [String: Task<Void, Never>] = [:]
}
