import Foundation

import FreeTubeStreamKit

/// Coalesces concurrent local stream extractions for the same video so size estimates and a
/// download started from the same sheet do not perform separate player requests.
actor NativeStreamExtractionCoordinator {
    static let shared = NativeStreamExtractionCoordinator()

    private struct InFlight {
        let id: UUID
        let task: Task<[FreeTubeStreamKit.Stream], Error>
    }

    private var inFlight: [String: InFlight] = [:]

    func streams(for videoID: String) async throws -> [FreeTubeStreamKit.Stream] {
        if let existing = inFlight[videoID] {
            return try await existing.task.value
        }
        let id = UUID()
        let task = Task.detached(priority: .userInitiated) { () async throws -> [FreeTubeStreamKit.Stream] in
            let youtube = YouTube(videoID: videoID, methods: [.local])
            let streams = try await youtube.streams
            logNativeClientOutcomes(youtube.playerClientOutcomes, videoID: videoID)
            return streams
        }
        inFlight[videoID] = InFlight(id: id, task: task)
        defer {
            if inFlight[videoID]?.id == id {
                inFlight[videoID] = nil
            }
        }
        return try await task.value
    }
}

private let nativeExtractionLog = AppLog(subsystem: "com.leshko.freetube", category: "NativeStreamService")

private func logNativeClientOutcomes(_ outcomes: [YouTube.PlayerClientOutcome], videoID: String) {
    for outcome in outcomes {
        nativeExtractionLog.info("Native client=\(outcome.clientName, privacy: .public) video=\(videoID, privacy: .public) status=\(outcome.playabilityStatus ?? "unknown", privacy: .public) hls=\(outcome.hasHLSManifest, privacy: .public) idMatch=\(outcome.matchesVideoID, privacy: .public) error=\(outcome.errorDomain ?? "none", privacy: .public)/\(outcome.errorCode ?? 0, privacy: .public)")
    }
}
