import Foundation

nonisolated enum PlaybackSource: Sendable, Hashable {
    case direct(URL)
    case localFile(URL)
    /// Separate video-only + audio-only streams that the player must stitch together via
    /// `AVMutableComposition`. This is how YouTube delivers most non-music VOD on the iOS-client
    /// endpoint — combined "progressive" formats and HLS manifests are reserved for a small subset.
    case composite(video: URL, audio: URL)

    var url: URL {
        switch self {
        case .direct(let url): return url
        case .localFile(let url): return url
        case .composite(let video, _): return video
        }
    }
}

/// Identifies the resolver that produced a candidate without exposing its signed URL.
enum PlaybackStrategy: String, Sendable, Hashable {
    case localFile = "local-file"
    case b5iIOS = "b5i-ios"
    case b5iTVHTML5 = "b5i-tvhtml5"
    case native = "native-youtubekit"
    case nativePaired = "native-paired-streams"
    case nativeProgressive = "native-progressive-experiment"
}

struct PlaybackCandidate: Sendable {
    let source: PlaybackSource
    let strategy: PlaybackStrategy
    let storyboard: VideoStoryboard?
    let captionTracks: [VideoCaptionTrack]
    let originalAudioLanguageCode: String?
    let originalTitle: String?
    let mimeTypeOverride: String?

    init(
        source: PlaybackSource,
        strategy: PlaybackStrategy,
        storyboard: VideoStoryboard? = nil,
        captionTracks: [VideoCaptionTrack] = [],
        originalAudioLanguageCode: String? = nil,
        originalTitle: String? = nil,
        mimeTypeOverride: String? = nil
    ) {
        self.source = source
        self.strategy = strategy
        self.storyboard = storyboard
        self.captionTracks = captionTracks
        self.originalAudioLanguageCode = originalAudioLanguageCode
        self.originalTitle = originalTitle
        self.mimeTypeOverride = mimeTypeOverride
    }
}

protocol PlaybackResolving {
    /// Returns the next usable candidate. A URL is only considered proven after AVPlayer reports
    /// `.readyToPlay`; callers exclude rejected strategies and ask again for the fallback.
    func resolve(
        video: Video,
        quality: VideoQuality,
        excluding strategies: Set<PlaybackStrategy>
    ) async throws -> PlaybackCandidate

    /// Resolves a file-style source for AVPlayer's rates above 2x. HLS is not a fallback here.
    func resolveForFastPlayback(video: Video, quality: VideoQuality) async throws -> PlaybackCandidate

    /// Forgets a URL that AVPlayer actually rejected, without evicting unrelated videos.
    func invalidateRejectedCandidate(
        _ candidate: PlaybackCandidate,
        videoID: String,
        quality: VideoQuality
    ) async
}

extension PlaybackResolving {
    func invalidateRejectedCandidate(
        _ candidate: PlaybackCandidate,
        videoID: String,
        quality: VideoQuality
    ) async {}
}
