import SwiftUI

/// Compact history artwork in the Library shelf. It uses the same thumbnail launch anchor as
/// feed rows, so opening from the shelf starts at the tapped image instead of the floating player.
@available(iOS 17.0, *)
struct LibraryVideoShelfCard: View {
    @Environment(PlayerStateManager.self) private var player
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @AppStorage("showHistoryProgressBars") private var showHistoryProgressBars = true
    @AppStorage("incognitoEnabled") private var incognitoEnabled = false
    @AppStorage("incognitoHideWatchProgress") private var incognitoHideWatchProgress = true
    @State private var launchAnchor = VideoLaunchAnchor()
    @State private var historyPlayback = HistoryPlaybackViewModel.shared

    let entry: WatchHistorySnapshot
    let canMarkComplete: Bool

    private var video: Video {
        Video(
            id: entry.videoID,
            title: entry.title,
            channelID: entry.channelID ?? "",
            channelName: entry.channelName,
            channelThumbnailURL: nil,
            thumbnailURL: entry.thumbnailURL,
            duration: entry.duration > 0 ? entry.duration : nil,
            viewCount: nil,
            publishedAt: nil,
            descriptionSnippet: nil,
            isLive: false,
            isShort: false
        )
    }

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            Button(action: openVideo) {
                cardContent
                    .accessibilityLabel("Play \(entry.title)")
            }
            .buttonStyle(ResponsiveButtonStyle())

            VideoMoreActionsMenu(
                video: video,
                offersPlay: true,
                onPlay: openVideo,
                offersPlayNext: true,
                onMarkComplete: markCompleteAction,
                onRemoveFromHistory: removeFromHistory,
                onRemoveFromCarousel: removeFromCarousel,
                verticalDots: true
            )
        }
    }

    private var cardContent: some View {
        VStack(alignment: .leading, spacing: 6) {
            VideoThumbnail(
                video: video,
                size: CGSize(width: 160, height: 90),
                progress: showHistoryProgressBars && !(incognitoEnabled && incognitoHideWatchProgress)
                    ? entry.resumableProgress : nil,
                watchStatus: showHistoryProgressBars && !(incognitoEnabled && incognitoHideWatchProgress)
                    ? entry.watchStatus : nil
            )
            .onGeometryChange(for: CGRect.self) { proxy in
                proxy.frame(in: .global)
            } action: { frame in
                launchAnchor.frame = frame
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.title)
                    .appFont(.caption, weight: .medium)
                    .foregroundStyle(.primary)
                    .lineLimit(MediaStyle.mediaTitleLineLimit(for: dynamicTypeSize))
                    .multilineTextAlignment(.leading)
                if !entry.channelName.isEmpty {
                    Text(entry.channelName)
                        .appFont(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .padding(.trailing, 32)
        }
        .frame(width: 160, alignment: .leading)
        .contentShape(Rectangle())
    }

    /// Only an unwatched entry with a known length, and never the playing video.
    private var markCompleteAction: (() -> Void)? {
        guard canMarkComplete,
              entry.duration > 0,
              player.currentVideo?.id != entry.videoID else { return nil }
        return { markComplete() }
    }

    private func openVideo() {
        player.prepareLaunch(for: entry.videoID, from: launchAnchor.frame)
        historyPlayback.open(entry, video: video, player: player)
    }

    private func markComplete() {
        Task {
            await PersistenceWriter.shared.updateWatchProgress(
                videoID: entry.videoID,
                position: entry.duration,
                duration: entry.duration,
                notifyObservers: true
            )
        }
    }

    private func removeFromHistory() {
        Task { await PersistenceWriter.shared.deleteWatchHistory(videoID: entry.videoID) }
    }

    private func removeFromCarousel() {
        Task {
            await PersistenceWriter.shared.setHiddenFromCarousel(videoID: entry.videoID, hidden: true)
        }
    }
}
