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
            let sizes = await nativeStreams.estimatedSizes(for: video)
            guard !sizes.isEmpty, !Task.isCancelled else { return }
            cache[video.id] = sizes
        }
        inFlight[video.id] = task
        return task
    }

    @ObservationIgnored private static var cache: [String: [VideoQuality: Int64]] = [:]
    @ObservationIgnored private static var inFlight: [String: Task<Void, Never>] = [:]
}
