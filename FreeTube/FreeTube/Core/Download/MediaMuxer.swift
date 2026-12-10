import AVFoundation
import Foundation

/// Combines downloaded tracks without re-encoding.
///
/// Every result is checked against its sources: an export can finish while reporting a wrong
/// length (fragmented MP4 timestamps), and a mismatch reports failure.
@available(iOS 17.0, *)
nonisolated enum MediaMuxer {
    private static let log = AppLog(subsystem: "com.leshko.freetube", category: "DownloadManager")

    /// Video plus audio into one MP4. False when the composition, the export or the result is unusable.
    static func combine(video: URL, audio: URL, into destination: URL) async -> Bool {
        let composition = AVMutableComposition()
        do {
            let videoAsset = AVURLAsset(url: video)
            let audioAsset = AVURLAsset(url: audio)
            let videoTracks = try await videoAsset.loadTracks(withMediaType: .video)
            let audioTracks = try await audioAsset.loadTracks(withMediaType: .audio)
            guard let sourceVideo = videoTracks.first,
                  let sourceAudio = audioTracks.first,
                  let videoTrack = composition.addMutableTrack(
                      withMediaType: .video,
                      preferredTrackID: kCMPersistentTrackID_Invalid
                  ),
                  let audioTrack = composition.addMutableTrack(
                      withMediaType: .audio,
                      preferredTrackID: kCMPersistentTrackID_Invalid
                  ) else {
                log.error("mux: no readable tracks videoTracks=\(videoTracks.count) audioTracks=\(audioTracks.count)")
                return false
            }
            let videoDuration = try await videoAsset.load(.duration)
            let audioDuration = try await audioAsset.load(.duration)
            try videoTrack.insertTimeRange(
                CMTimeRange(start: .zero, duration: videoDuration),
                of: sourceVideo,
                at: .zero
            )
            videoTrack.preferredTransform = try await sourceVideo.load(.preferredTransform)
            try audioTrack.insertTimeRange(
                CMTimeRange(start: .zero, duration: audioDuration),
                of: sourceAudio,
                at: .zero
            )
            let longest = videoDuration.seconds >= audioDuration.seconds ? videoDuration : audioDuration
            return await export(composition, to: destination, expected: longest)
        } catch {
            log.error("mux: insert failed: \(error, privacy: .public)")
            return false
        }
    }

    /// Audio into an MP4 container, for audio-only downloads.
    static func audioOnly(_ source: URL, into destination: URL) async -> Bool {
        let composition = AVMutableComposition()
        do {
            let asset = AVURLAsset(url: source)
            guard let sourceAudio = try await asset.loadTracks(withMediaType: .audio).first,
                  let track = composition.addMutableTrack(
                      withMediaType: .audio,
                      preferredTrackID: kCMPersistentTrackID_Invalid
                  ) else { return false }
            let duration = try await asset.load(.duration)
            try track.insertTimeRange(
                CMTimeRange(start: .zero, duration: duration),
                of: sourceAudio,
                at: .zero
            )
            return await export(composition, to: destination, expected: duration)
        } catch {
            return false
        }
    }

    /// One stream into an MP4 container, keeping its existing tracks.
    static func remux(_ source: URL, into destination: URL) async -> Bool {
        let asset = AVURLAsset(url: source)
        guard let duration = try? await asset.load(.duration) else { return false }
        return await export(asset, to: destination, expected: duration)
    }

    private static func export(
        _ asset: AVAsset,
        to destination: URL,
        expected: CMTime
    ) async -> Bool {
        guard let exporter = AVAssetExportSession(
            asset: asset,
            presetName: AVAssetExportPresetPassthrough
        ) else { return false }
        try? FileManager.default.removeItem(at: destination)
        exporter.outputURL = destination
        exporter.outputFileType = .mp4
        exporter.shouldOptimizeForNetworkUse = true
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                exporter.exportAsynchronously { continuation.resume() }
            }
        } onCancel: {
            exporter.cancelExport()
        }
        guard exporter.status == .completed else {
            let reason = exporter.error.map { "\(($0 as NSError).domain)/\(($0 as NSError).code)" } ?? "none"
            log.error("mux: export status=\(exporter.status.rawValue) error=\(reason)")
            try? FileManager.default.removeItem(at: destination)
            return false
        }
        guard await hasExpectedDuration(destination, expected: expected) else {
            try? FileManager.default.removeItem(at: destination)
            return false
        }
        return true
    }

    /// A wrong length is the failure this guards against, so a mismatch counts as failure.
    private static func hasExpectedDuration(_ url: URL, expected: CMTime) async -> Bool {
        guard expected.isValid, expected.isNumeric, expected.seconds > 0 else { return true }
        guard let actual = try? await AVURLAsset(url: url).load(.duration) else {
            log.error("mux: output unreadable")
            return false
        }
        let tolerance = max(2, expected.seconds * 0.02)
        if abs(actual.seconds - expected.seconds) > tolerance {
            log.error("mux: duration \(actual.seconds)s expected \(expected.seconds)s")
            return false
        }
        return true
    }
}
