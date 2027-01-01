import AVFoundation
import Foundation

/// Combines downloaded tracks without re-encoding and checks each result against its sources.
@available(iOS 17.0, *)
nonisolated enum MediaMuxer {
    private static let log = AppLog(subsystem: "com.leshko.freetube", category: "DownloadManager")

    struct Interrupted: Error {}

    /// Video plus audio into one MP4. False when the composition, the export or the result is unusable.
    static func combine(video: URL, audio: URL, into destination: URL) async -> Bool {
        do {
            try await combineThrowing(video: video, audio: audio, into: destination)
            return true
        } catch {
            log.error("mux: combine failed: \(errorChain((error as NSError)), privacy: .public)")
            return false
        }
    }

    static func combineThrowing(video: URL, audio: URL, into destination: URL) async throws {
        let composition = AVMutableComposition()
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
            throw DownloadFailure.remuxFailed
        }
        let videoDuration = measuredDuration(of: try await videoAsset.load(.duration), file: video)
        let audioDuration = measuredDuration(of: try await audioAsset.load(.duration), file: audio)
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
        try await exportThrowing(composition, to: destination, expected: longest)
        let output = AVURLAsset(url: destination)
        do {
            guard let video = try await output.loadTracks(withMediaType: .video).first,
                  let audio = try await output.loadTracks(withMediaType: .audio).first,
                  try hasSamples(in: output, track: video, endingAt: videoDuration.seconds),
                  try hasSamples(in: output, track: audio, endingAt: audioDuration.seconds) else {
                throw DownloadFailure.remuxFailed
            }
        } catch {
            try? FileManager.default.removeItem(at: destination)
            throw error
        }
    }

    static func audioOnly(_ source: URL, into destination: URL) async -> Bool {
        let composition = AVMutableComposition()
        do {
            let asset = AVURLAsset(url: source)
            guard let sourceAudio = try await asset.loadTracks(withMediaType: .audio).first,
                  let track = composition.addMutableTrack(
                      withMediaType: .audio,
                      preferredTrackID: kCMPersistentTrackID_Invalid
                  ) else { return false }
            let duration = measuredDuration(of: try await asset.load(.duration), file: source)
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

    /// AVFoundation reports a doubled duration for some adaptive DASH files while their samples end at
    /// the real length, so the length is read from the file's own boxes. Only a header that disagrees
    /// with the boxes is replaced, and a file whose boxes cannot be read keeps its header.
    private static func measuredDuration(of reported: CMTime, file: URL) -> CMTime {
        guard reported.isValid, reported.seconds.isFinite, reported.seconds > 0 else { return reported }
        guard let end = MP4DurationReader.seconds(of: file), end.isFinite, end > 0 else {
            log.notice("mux: boxes unreadable; keeping \(reported.seconds, privacy: .public)s")
            return reported
        }
        guard abs(end - reported.seconds) > max(1, reported.seconds * 0.01) else { return reported }
        log.notice("mux: header duration \(reported.seconds, privacy: .public)s measured \(end, privacy: .public)s from its boxes")
        return CMTime(seconds: end, preferredTimescale: 600)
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

    private static func errorChain(_ error: NSError) -> String {
        var parts = ["\(error.domain)/\(error.code)"]
        var current = error
        for _ in 0..<3 {
            guard let next = current.userInfo[NSUnderlyingErrorKey] as? NSError else { break }
            parts.append("\(next.domain)/\(next.code)")
            current = next
        }
        return parts.joined(separator: " -> ")
    }

    private static func export(
        _ asset: AVAsset,
        to destination: URL,
        expected: CMTime
    ) async -> Bool {
        do {
            try await exportThrowing(asset, to: destination, expected: expected)
            return true
        } catch {
            return false
        }
    }

    private static func exportThrowing(
        _ asset: AVAsset,
        to destination: URL,
        expected: CMTime
    ) async throws {
        guard let exporter = AVAssetExportSession(
            asset: asset,
            presetName: AVAssetExportPresetPassthrough
        ) else { throw DownloadFailure.remuxFailed }
        try? FileManager.default.removeItem(at: destination)
        exporter.outputURL = destination
        exporter.outputFileType = .mp4
        exporter.shouldOptimizeForNetworkUse = true
        let outcome = await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<AVAssetExportSession.Status, Never>) in
                exporter.exportAsynchronously { continuation.resume(returning: exporter.status) }
            }
        } onCancel: {
            exporter.cancelExport()
        }
        guard outcome == .completed else {
            let reason = exporter.error.map { Self.errorChain($0 as NSError) } ?? "none"
            if outcome == .cancelled {
                log.notice("mux: export interrupted error=\(reason, privacy: .public)")
            } else {
                log.error("mux: export status=\(outcome.rawValue, privacy: .public) error=\(reason, privacy: .public)")
            }
            try? FileManager.default.removeItem(at: destination)
            if outcome == .cancelled {
                if Task.isCancelled { throw CancellationError() }
                throw Interrupted()
            }
            throw exporter.error ?? DownloadFailure.remuxFailed
        }
        guard await hasExpectedDuration(destination, expected: expected) else {
            try? FileManager.default.removeItem(at: destination)
            throw DownloadFailure.remuxFailed
        }
    }

    /// A wrong length is the failure this guards against, so a mismatch counts as failure. The boxes
    /// are read first: the same doubled header that AVFoundation reports is also what it writes.
    private static func hasExpectedDuration(_ url: URL, expected: CMTime) async -> Bool {
        guard expected.isValid, expected.isNumeric, expected.seconds > 0 else { return true }
        var measured = MP4DurationReader.seconds(of: url)
        if measured == nil {
            measured = (try? await AVURLAsset(url: url).load(.duration))?.seconds
        }
        guard let measured, measured.isFinite, measured > 0 else {
            log.error("mux: output unreadable")
            return false
        }
        let tolerance = max(2, expected.seconds * 0.02)
        if abs(measured - expected.seconds) > tolerance {
            log.error("mux: duration \(measured)s expected \(expected.seconds)s")
            return false
        }
        return true
    }
}
