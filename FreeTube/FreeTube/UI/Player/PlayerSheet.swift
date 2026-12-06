import Foundation

/// The sheets the expanded player can present. One value drives one `.sheet(item:)`, so only one
/// can be open at a time and each carries the data it needs.
@available(iOS 17.0, *)
enum PlayerSheet: Identifiable, Hashable {
    case shareFile(URL)
    case addToPlaylist(Video)
    case transcript
    case playbackDetails
    case channelPreview(ChannelPreviewRequest)

    var id: String {
        switch self {
        case .shareFile(let url): return "share-\(url.absoluteString)"
        case .addToPlaylist(let video): return "playlist-\(video.id)"
        case .transcript: return "transcript"
        case .playbackDetails: return "details"
        case .channelPreview(let request): return "channel-\(request.id)"
        }
    }
}
