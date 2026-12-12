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
            let videoDuration = try measuredDuration(
                of: try await videoAsset.load(.duration), asset: videoAsset, track: sourceVideo
            )
            let audioDuration = try measuredDuration(
                of: try await audioAsset.load(.duration), asset: audioAsset, track: sourceAudio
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
            let duration = try measuredDuration(
                of: try await asset.load(.duration), asset: asset, track: sourceAudio
            )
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

    /// Some fragmented DASH files report a doubled duration in their header while the samples end at
    /// the real length, so the last sample is measured instead of trusting the header. The HLS item
    /// and the file size both showed the real length; only a header that disagrees is replaced.
    private static func measuredDuration(
        of reported: CMTime,
        asset: AVAsset,
        track: AVAssetTrack
    ) throws -> CMTime {
        guard reported.isValid, reported.seconds.isFinite, reported.seconds > 0 else {
            throw DownloadFailure.validationFailed
        }
        let end = try lastSampleEnd(in: asset, track: track, reported: reported.seconds)
        guard abs(end - reported.seconds) > max(1, reported.seconds * 0.01) else { return reported }
        log.notice("mux: header duration \(reported.seconds, privacy: .public)s measured \(end, privacy: .public)s from its samples")
        return CMTime(seconds: end, preferredTimescale: 600)
    }

    /// The presentation time of the track's last sample, probed from the end it reports.
    private static func lastSampleEnd(
        in asset: AVAsset,
        track: AVAssetTrack,
        reported: Double
    ) throws -> Double {
        let window = 4.0
        if let last = try lastTimestamp(
            in: asset, track: track, from: max(0, reported - window), to: reported
        ) {
            return last
        }
        // The header claims more than the samples contain: find where they really stop.
        var low = 0.0
        var high = reported
        while high - low > window {
            let mid = (low + high) / 2
            if try lastTimestamp(in: asset, track: track, from: max(0, mid - window), to: mid) != nil {
                low = mid
            } else {
                high = mid
            }
        }
        guard let last = try lastTimestamp(
            in: asset, track: track, from: low, to: high + window
        ) else {
            throw DownloadFailure.validationFailed
        }
        return last
    }

    /// The latest presentation timestamp carrying samples in the span, or nil when there is none.
    private static func lastTimestamp(
        in asset: AVAsset,
        track: AVAssetTrack,
        from start: Double,
        to end: Double
    ) throws -> Double? {
        guard start.isFinite, start >= 0, end.isFinite, end > 0, start < end else { return nil }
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
        var last: Double?
        while let sample = output.copyNextSampleBuffer() {
            let timestamp = CMSampleBufferGetPresentationTimeStamp(sample).seconds
            guard CMSampleBufferGetNumSamples(sample) > 0,
                  timestamp.isFinite, timestamp >= start - 0.1 else { continue }
            if timestamp <= end { last = max(last ?? timestamp, timestamp) }
        }
        if reader.status == .failed { throw reader.error ?? DownloadFailure.validationFailed }
        return last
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
