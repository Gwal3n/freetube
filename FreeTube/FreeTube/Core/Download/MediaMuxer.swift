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
    static func combine(
        video: URL,
        audio: URL,
        into destination: URL,
        videoDurationHint: Double? = nil,
        audioDurationHint: Double? = nil,
        referenceDuration: Double? = nil
    ) async -> Bool {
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
            let reportedVideo = try await videoAsset.load(.duration)
            let reportedAudio = try await audioAsset.load(.duration)
            let videoDuration = try verifiedDuration(
                reportedVideo, hint: videoDurationHint, reference: referenceDuration ?? audioDurationHint,
                asset: videoAsset, track: sourceVideo
            )
            let audioDuration = try verifiedDuration(
                reportedAudio, hint: audioDurationHint, reference: referenceDuration ?? videoDurationHint,
                asset: audioAsset, track: sourceAudio
            )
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
            let longest = CMTimeMaximum(videoDuration, audioDuration)
            guard await export(composition, to: destination, expected: longest) else { return false }
            if videoDuration != reportedVideo || audioDuration != reportedAudio {
                let output = AVURLAsset(url: destination)
                do {
                    guard let video = try await output.loadTracks(withMediaType: .video).first,
                          let audio = try await output.loadTracks(withMediaType: .audio).first,
                          try hasSamples(in: output, track: video, endingAt: videoDuration.seconds),
                          try hasSamples(in: output, track: audio, endingAt: audioDuration.seconds) else {
                        throw DownloadFailure.validationFailed
                    }
                } catch {
                    try? FileManager.default.removeItem(at: destination)
                    throw error
                }
            }
            return true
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

    /// AVFoundation reports a doubled duration for some adaptive DASH files: the URL and metadata
    /// agree on the real length while both tracks' samples stop there. Only that exact case is
    /// corrected, and it must be proven by samples ending at the shorter length.
    private static func verifiedDuration(
        _ reported: CMTime,
        hint: Double?,
        reference: Double?,
        asset: AVAsset,
        track: AVAssetTrack
    ) throws -> CMTime {
        guard reported.isValid, reported.seconds.isFinite, reported.seconds > 0 else {
            throw DownloadFailure.validationFailed
        }
        guard let hint, hint.isFinite, hint > 0,
              let reference, reference.isFinite, reference > 10,
              abs(hint - reference) <= max(2, reference * 0.05),
              reported.seconds > reference * 1.8,
              reported.seconds < reference * 2.2 else {
            return reported
        }
        guard try hasSamples(in: asset, track: track, endingAt: hint),
              try !hasSamples(in: asset, track: track, startingAt: hint + 1, endingAt: reported.seconds) else {
            log.notice("mux: doubled duration not confirmed by samples reported=\(reported.seconds, privacy: .public)s hint=\(hint, privacy: .public)s")
            return reported
        }
        log.notice("mux: doubled duration corrected to \(hint, privacy: .public)s (reported \(reported.seconds, privacy: .public)s)")
        return CMTime(seconds: hint, preferredTimescale: 600)
    }

    /// Decodes the given span; headers alone are not proof that samples exist.
    private static func hasSamples(
        in asset: AVAsset,
        track: AVAssetTrack,
        startingAt start: Double = 0,
        endingAt end: Double
    ) throws -> Bool {
        guard end.isFinite, end > 0 else { return false }
        guard start.isFinite, start >= 0, start < end else { return false }
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        guard reader.canAdd(output) else { throw DownloadFailure.validationFailed }
        reader.add(output)
        reader.timeRange = CMTimeRange(
            start: CMTime(seconds: start, preferredTimescale: 600),
            duration: CMTime(seconds: end - start, preferredTimescale: 600)
        )
        guard reader.startReading() else { throw reader.error ?? DownloadFailure.validationFailed }
        defer { reader.cancelReading() }
        while let sample = output.copyNextSampleBuffer() {
            let timestamp = CMSampleBufferGetPresentationTimeStamp(sample).seconds
            if CMSampleBufferGetNumSamples(sample) > 0,
               timestamp.isFinite, timestamp >= start - 0.1, timestamp <= end {
                return true
            }
        }
        if reader.status == .failed { throw reader.error ?? DownloadFailure.validationFailed }
        return false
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
