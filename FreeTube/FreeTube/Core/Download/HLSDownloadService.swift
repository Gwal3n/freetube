import Foundation

/// Saves an HLS stream without ffmpeg: the playlists' init segment and media segments are fetched,
/// joined into fragmented MP4 files, and combined by `MediaMuxer`. HLS is the only source left when
/// the CDN refuses every direct URL for a video.
@available(iOS 17.0, *)
nonisolated enum HLSDownloadService {
    /// The local files a download produced. `media` is the audio rendition for an audio-only download.
    struct Files: Sendable {
        let media: URL
        let audio: URL?
    }

    /// Segments are small, so several requests stay in flight while the players' order is kept.
    /// Sixteen kept a 1080p download at about 3 MB/s.
    private static let concurrentSegments = 16
    private static let log = AppLog(subsystem: "com.leshko.freetube", category: "DownloadManager")

    static func download(
        manifest: URL,
        into directory: URL,
        stem: String,
        maxHeight: Int,
        audioOnly: Bool,
        onProgress: @escaping @Sendable (Double) -> Void
    ) async throws -> Files {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let reader = HLSManifestReader()

        switch try await reader.playlists(inManifestAt: manifest, maxHeight: maxHeight) {
        case .single(let playlist):
            let file = directory.appendingPathComponent("\(stem).hls.media.mp4")
            try await save(playlist, as: file, with: reader, report: onProgress)
            return Files(media: file, audio: nil)
        case .variants(let video, let audio):
            if audioOnly {
                guard let audio else { throw DownloadFailure.noFormats }
                let file = directory.appendingPathComponent("\(stem).hls.audio.m4a")
                try await save(audio, as: file, with: reader, report: onProgress)
                return Files(media: file, audio: nil)
            }
            guard let audio else {
                let file = directory.appendingPathComponent("\(stem).hls.video.mp4")
                try await save(video, as: file, with: reader, report: onProgress)
                return Files(media: file, audio: nil)
            }
            // Video is nearly all of the bytes, so audio takes the last tenth of the bar.
            let videoFile = directory.appendingPathComponent("\(stem).hls.video.mp4")
            let audioFile = directory.appendingPathComponent("\(stem).hls.audio.m4a")
            try await save(video, as: videoFile, with: reader) { onProgress($0 * 0.9) }
            try await save(audio, as: audioFile, with: reader) { onProgress(0.9 + $0 * 0.1) }
            return Files(media: videoFile, audio: audioFile)
        }
    }

    // MARK: - Segments

    /// Fetches every segment of one playlist into the background session's part files, then joins
    /// them in playlist order. The session keeps the transfer alive while the app is suspended.
    private static func save(
        _ playlist: URL,
        as destination: URL,
        with reader: HLSManifestReader,
        report: @Sendable (Double) -> Void
    ) async throws {
        let media = try await reader.mediaPlaylist(at: playlist)
        let segments = [media.initSegment].compactMap { $0 } + media.segments
        guard !segments.isEmpty else { throw DownloadFailure.noFormats }

        let parts = segments.indices.map { destination.appendingPathExtension("part-\($0)") }
        defer { parts.forEach { try? FileManager.default.removeItem(at: $0) } }
        log.info("hls \(destination.lastPathComponent): segments=\(segments.count) ext=\(segments[0].url.pathExtension) init=\(media.initSegment != nil)")

        var completed = 0
        var next = 0
        try await withThrowingTaskGroup(of: Void.self) { group in
            while next < min(concurrentSegments, segments.count) {
                let index = next
                group.addTask { try await segment(segments[index], to: parts[index]) }
                next += 1
            }
            while try await group.next() != nil {
                completed += 1
                report(Double(completed) / Double(segments.count))
                if next < segments.count {
                    let index = next
                    group.addTask { try await segment(segments[index], to: parts[index]) }
                    next += 1
                }
            }
        }
        try assemble(parts, into: destination)
        let head = Self.header(of: destination)
        log.info("hls \(destination.lastPathComponent): assembled bytes=\(fileSize(at: destination)) head=\(head)")
    }

    private static func header(of url: URL) -> String {
        guard let input = try? FileHandle(forReadingFrom: url) else { return "unreadable" }
        defer { try? input.close() }
        let bytes = (try? input.read(upToCount: 12)) ?? Data()
        return bytes.map { String(format: "%02x", $0) }.joined(separator: " ")
    }

    /// One segment, retried so a dropped connection does not restart the whole download.
    private static func segment(_ segment: HLSSegment, to destination: URL) async throws {
        var request = URLRequest(url: segment.url)
        request.timeoutInterval = 60
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        if let bytes = segment.bytes {
            request.setValue("bytes=\(bytes.lowerBound)-\(bytes.upperBound)", forHTTPHeaderField: "Range")
        }
        var lastFailure: Error = DownloadFailure.unavailable
        for attempt in 1...3 {
            do {
                try await BackgroundTransferService.shared.download(
                    request: request,
                    to: destination,
                    onProgress: { _, _ in }
                )
                if let bytes = segment.bytes,
                   fileSize(at: destination) != bytes.upperBound - bytes.lowerBound + 1 {
                    throw DownloadFailure.incompleteTransfer
                }
                return
            } catch is CancellationError {
                throw CancellationError()
            } catch let failure as DownloadFailure where failure == .forbidden {
                throw failure
            } catch {
                lastFailure = error
                if attempt < 3 {
                    try? await Task.sleep(for: .milliseconds(300 * attempt))
                }
            }
        }
        throw lastFailure
    }

    /// Joins the segments in playlist order; the init segment leads and names the tracks.
    private static func assemble(_ parts: [URL], into destination: URL) throws {
        try? FileManager.default.removeItem(at: destination)
        guard FileManager.default.createFile(atPath: destination.path, contents: nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        let output = try FileHandle(forWritingTo: destination)
        defer { try? output.close() }
        for part in parts {
            let input = try FileHandle(forReadingFrom: part)
            defer { try? input.close() }
            while let chunk = try input.read(upToCount: 1_048_576), !chunk.isEmpty {
                try output.write(contentsOf: chunk)
            }
        }
        try output.synchronize()
    }

    private static func fileSize(at url: URL) -> Int64 {
        ((try? FileManager.default.attributesOfItem(atPath: url.path)[.size]) as? NSNumber)?.int64Value ?? 0
    }
}
