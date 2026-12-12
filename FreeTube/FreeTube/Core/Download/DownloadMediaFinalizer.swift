import AVFoundation
import Foundation
import OSLog

/// Validates completed downloads and combines separate video and audio tracks. All download
/// sources use the same checks before the manager publishes a file as completed.
@available(iOS 17.0, *)
@MainActor
final class DownloadMediaFinalizer {
    static let minimumFileSize: Int64 = 64 * 1_024

    private let log = AppLog(subsystem: "com.leshko.freetube", category: "DownloadManager")

    /// A filesystem path alone is not proof that a download succeeded. CDN rejections can leave
    /// undersized or unplayable files behind, so validate before writing metadata.
    func validateFile(at url: URL, quality: VideoQuality, videoID: String) async throws {
        guard FileManager.default.fileExists(atPath: url.path),
              let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attributes[.size] as? NSNumber,
              size.int64Value >= Self.minimumFileSize else {
            log.error("download[\(videoID, privacy: .public)] validation: output missing or smaller than \(Self.minimumFileSize, privacy: .public) bytes")
            throw DownloadFailure.validationFailed
        }

        let asset = AVURLAsset(url: url)
        do {
            async let playableTask = asset.load(.isPlayable)
            async let durationTask = asset.load(.duration)
            async let videoTracksTask = asset.loadTracks(withMediaType: .video)
            async let audioTracksTask = asset.loadTracks(withMediaType: .audio)
            let (playable, duration, videoTracks, audioTracks) = try await (
                playableTask, durationTask, videoTracksTask, audioTracksTask
            )
            let seconds = duration.seconds
            let hasExpectedTracks = quality == .audioOnly
                ? !audioTracks.isEmpty
                : !videoTracks.isEmpty && !audioTracks.isEmpty
            guard playable, seconds.isFinite, seconds > 0, hasExpectedTracks else {
                log.error("download[\(videoID, privacy: .public)] validation: playable=\(playable, privacy: .public) duration=\(seconds, privacy: .public) videoTracks=\(videoTracks.count, privacy: .public) audioTracks=\(audioTracks.count, privacy: .public)")
                throw DownloadFailure.validationFailed
            }
            if let videoTrack = videoTracks.first,
               let size = try? await videoTrack.load(.naturalSize),
               size.width.isFinite, size.height.isFinite,
               abs(size.width) < 100_000, abs(size.height) < 100_000 {
                log.info("download[\(videoID, privacy: .public)] output video dimensions=\(Int(size.width), privacy: .public)x\(Int(size.height), privacy: .public)")
            }
            log.info("download[\(videoID, privacy: .public)] validation passed: size=\(size.int64Value, privacy: .public) duration=\(seconds, privacy: .public)s videoTracks=\(videoTracks.count, privacy: .public) audioTracks=\(audioTracks.count, privacy: .public)")
        } catch let failure as DownloadFailure {
            throw failure
        } catch {
            log.error("download[\(videoID, privacy: .public)] validation could not read asset: \(String(describing: error), privacy: .public)")
            throw DownloadFailure.validationFailed
        }
    }

    /// Combines DASH video and audio. AVFoundation copies both tracks without re-encoding.
    /// `videoDuration` is the library's own length: some adaptive sources report a doubled
    /// duration to AVFoundation, and the muxer only corrects that when the URL lengths prove it.
    func mux(video: URL, audio: URL, destination: URL, videoDuration: TimeInterval?) async throws {
        guard await MediaMuxer.combine(
            video: video,
            audio: audio,
            into: destination,
            videoDurationHint: declaredDuration(of: video),
            audioDurationHint: declaredDuration(of: audio),
            referenceDuration: videoDuration
        ) else {
            log.error("mux failed for \(destination.lastPathComponent, privacy: .public)")
            throw DownloadFailure.remuxFailed
        }
        log.info("mux via AVFoundation: \(destination.lastPathComponent, privacy: .public)")

        let asset = AVURLAsset(url: destination)
        if let duration = try? await asset.load(.duration) {
            log.info("muxed file duration=\(duration.seconds, privacy: .public)s path=\(destination.lastPathComponent, privacy: .public)")
        }
    }

    /// Signed stream URLs carry their own length as `dur`, which AVFoundation can report doubled.
    private func declaredDuration(of url: URL) -> TimeInterval? {
        guard let value = URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?.first(where: { $0.name == "dur" })?.value,
              let duration = Double(value), duration.isFinite, duration > 0 else { return nil }
        return duration
    }
}
