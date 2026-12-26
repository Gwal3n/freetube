import SwiftUI
import SwiftData
import UIKit

/// Trailing ellipsis Menu for video rows; actions match the long-press context menu.
@available(iOS 17.0, *)
struct VideoMoreActionsMenu: View {
    let video: Video
    var offersPlay = false
    var onPlay: (() -> Void)? = nil
    var offersPlayNext = false
    var onRemoveFromUpNext: (() -> Void)? = nil
    var onOpenChannel: (() -> Void)? = nil
    var onMarkComplete: (() -> Void)? = nil
    var onRemoveFromHistory: (() -> Void)? = nil
    var onRemoveFromCarousel: (() -> Void)? = nil
    var verticalDots = false

    @Environment(PlayerStateManager.self) private var player
    @Environment(AppErrorPresenter.self) private var errorPresenter
    @State private var downloadSheet: DownloadSheet?
    @State private var addToPlaylistVideo: Video?
    @State private var savedMomentsVideo: Video?
    @State private var downloadModel: PlayerActionsModel?
    @State private var showingDownloadDetails = false

    init(
        video: Video,
        offersPlay: Bool = false,
        onPlay: (() -> Void)? = nil,
        offersPlayNext: Bool = false,
        onRemoveFromUpNext: (() -> Void)? = nil,
        onOpenChannel: (() -> Void)? = nil,
        onMarkComplete: (() -> Void)? = nil,
        onRemoveFromHistory: (() -> Void)? = nil,
        onRemoveFromCarousel: (() -> Void)? = nil,
        verticalDots: Bool = false
    ) {
        self.video = video
        self.offersPlay = offersPlay
        self.onPlay = onPlay
        self.offersPlayNext = offersPlayNext
        self.onRemoveFromUpNext = onRemoveFromUpNext
        self.onOpenChannel = onOpenChannel
        self.onMarkComplete = onMarkComplete
        self.onRemoveFromHistory = onRemoveFromHistory
        self.onRemoveFromCarousel = onRemoveFromCarousel
        self.verticalDots = verticalDots
    }

    var body: some View {
        Menu {
            VideoActionsContent(
                video: video,
                offersPlay: offersPlay,
                onPlay: onPlay,
                offersPlayNext: offersPlayNext,
                onRemoveFromUpNext: onRemoveFromUpNext,
                onOpenChannel: onOpenChannel,
                onDownload: startDownload,
                onShowDownloadDetails: { showingDownloadDetails = true },
                downloadSheet: $downloadSheet,
                addToPlaylistVideo: $addToPlaylistVideo,
                savedMomentsVideo: $savedMomentsVideo
            )
            extraActions
        } label: {
            if verticalDots {
                VStack(spacing: 2) {
                    ForEach(0..<3, id: \.self) { _ in
                        Circle()
                            .fill(Color.secondary)
                            .frame(width: 3, height: 3)
                    }
                }
                .padding(.trailing, 4)
                .padding(.bottom, 4)
                .frame(width: MediaStyle.actionSize, height: MediaStyle.actionSize, alignment: .bottomTrailing)
                .contentShape(Rectangle())
            } else {
                Image(systemName: "ellipsis")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: MediaStyle.actionSize, height: MediaStyle.actionSize)
                    .contentShape(Rectangle())
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("More video actions")
        .sheet(item: $downloadSheet) { sheet in
            switch sheet {
            case .share(let url):
                ActivityShareSheet(activityItems: [url])
            case .export(let url):
                DownloadedFileExportPicker(fileURL: url) { downloadSheet = nil }
            }
        }
        .sheet(item: $addToPlaylistVideo) { video in
            AddToPlaylistSheet(video: video)
        }
        .sheet(item: $savedMomentsVideo) { video in
            SavedMomentsSheet(video: video) { selectedVideo in
                let preservesPlaylist = player.activePlaylist != nil
                    && player.queue.items.contains(where: { $0.id == selectedVideo.id })
                player.load(selectedVideo, skipRecommendations: preservesPlaylist)
            }
        }
        .sheet(isPresented: $showingDownloadDetails) {
            DownloadDetailsSheet(video: video, onDownload: startDownload)
        }
        .onChange(of: downloadModel?.downloadError?.id) { _, _ in
            guard let error = downloadModel?.downloadError else { return }
            errorPresenter.present(error)
        }
    }

    private func startDownload(_ quality: VideoQuality) {
        let model = downloadModel ?? PlayerActionsModel()
        downloadModel = model
        model.startDownload(video, quality: quality)
    }

    @ViewBuilder
    private var extraActions: some View {
        if onMarkComplete != nil || onRemoveFromCarousel != nil || onRemoveFromHistory != nil {
            Divider()
            if let onMarkComplete {
                Button(action: onMarkComplete) {
                    Label("Mark as complete", systemImage: "checkmark.circle")
                }
            }
            if let onRemoveFromCarousel {
                Button(action: onRemoveFromCarousel) {
                    Label("Remove from carousel", systemImage: "minus.circle")
                }
            }
            if let onRemoveFromHistory {
                Button(role: .destructive, action: onRemoveFromHistory) {
                    Label("Remove from history", systemImage: "trash")
                }
            }
        }
    }

}

@available(iOS 17.0, *)
private struct VideoActionsContent: View {
    let video: Video
    let offersPlay: Bool
    let onPlay: (() -> Void)?
    let offersPlayNext: Bool
    let onRemoveFromUpNext: (() -> Void)?
    let onOpenChannel: (() -> Void)?
    let onDownload: (VideoQuality) -> Void
    let onShowDownloadDetails: () -> Void
    @Binding var downloadSheet: DownloadSheet?
    @Binding var addToPlaylistVideo: Video?
    @Binding var savedMomentsVideo: Video?

    @Environment(\.modelContext) private var modelContext
    @Environment(PlayerStateManager.self) private var player
    @State private var blocklist = VideoBlocklist.shared
    @State private var savedMomentStore = SavedMomentStore.shared

    init(
        video: Video,
        offersPlay: Bool,
        onPlay: (() -> Void)?,
        offersPlayNext: Bool,
        onRemoveFromUpNext: (() -> Void)?,
        onOpenChannel: (() -> Void)?,
        onDownload: @escaping (VideoQuality) -> Void,
        onShowDownloadDetails: @escaping () -> Void,
        downloadSheet: Binding<DownloadSheet?>,
        addToPlaylistVideo: Binding<Video?>,
        savedMomentsVideo: Binding<Video?>
    ) {
        self.video = video
        self.offersPlay = offersPlay
        self.onPlay = onPlay
        self.offersPlayNext = offersPlayNext
        self.onRemoveFromUpNext = onRemoveFromUpNext
        self.onOpenChannel = onOpenChannel
        self.onDownload = onDownload
        self.onShowDownloadDetails = onShowDownloadDetails
        _downloadSheet = downloadSheet
        _addToPlaylistVideo = addToPlaylistVideo
        _savedMomentsVideo = savedMomentsVideo
    }

    @ViewBuilder
    var body: some View {
        if offersPlay {
            Button {
                if let onPlay { onPlay() } else { player.load(video) }
            } label: {
                Label("Play", systemImage: "play.fill")
            }
        }
        if offersPlayNext {
            Button {
                player.enqueueNext(video)
            } label: {
                Label("Play next", systemImage: "text.insert")
            }
            .disabled(player.currentVideo == nil || player.currentVideo?.id == video.id)
            Button {
                player.enqueue(video)
            } label: {
                Label("Add to queue", systemImage: "text.badge.plus")
            }
            .disabled(
                player.currentVideo == nil
                    || player.currentVideo?.id == video.id
                    || player.manualQueue.contains(where: { $0.id == video.id })
            )
            Divider()
        }
        if !video.channelID.isEmpty || onOpenChannel != nil {
            Button {
                if let onOpenChannel {
                    onOpenChannel()
                    return
                }
                let channelID = video.channelID
                let wasExpanded = player.fullScreenPresented
                if wasExpanded { player.fullScreenPresented = false }
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(wasExpanded ? 180 : 100))
                    NotificationCenter.default.post(name: .freetubeOpenChannel, object: channelID)
                }
            } label: {
                Label("Go to channel", systemImage: "person.crop.circle")
            }
        }
        Button {
            if let url = watchURL { UIApplication.shared.open(url) }
        } label: {
            Label("Open in browser", systemImage: "safari")
        }
        if let localFile = DownloadManager.shared.localFile(for: video.id) {
            Button {
                downloadSheet = .share(localFile)
            } label: {
                Label("Open in…", systemImage: "square.and.arrow.up")
            }
        }
        Button {
            if let url = watchURL { UIPasteboard.general.string = url.absoluteString }
        } label: {
            Label("Copy URL", systemImage: "link")
        }
        Divider()
        Menu {
            DownloadOptionsContent(video: video, onSelect: onDownload, onShowDetails: onShowDownloadDetails)
        } label: {
            Label("Download", systemImage: "arrow.down.circle")
        }
        Button {
            addToPlaylistVideo = video
        } label: {
            Label("Save", systemImage: "bookmark")
        }
        savedMomentsMenu
        if !video.channelID.isEmpty || !video.channelName.isEmpty {
            Divider()
            Button {
                blocklist.blockChannel(id: video.channelID, name: video.channelName)
            } label: {
                Label("Block channel", systemImage: "hand.raised")
            }
        }
        if DownloadManager.shared.localFile(for: video.id) != nil {
            Divider()
            Button(role: .destructive) {
                DownloadManager.shared.deleteDownloaded(videoID: video.id, context: modelContext)
            } label: {
                Label("Remove downloaded file", systemImage: "trash")
            }
        }
        if let onRemoveFromUpNext {
            Divider()
            Button(role: .destructive, action: onRemoveFromUpNext) {
                Label("Remove from Up Next", systemImage: "trash")
            }
        }
    }

    // MARK: - Helpers

    @ViewBuilder
    private var savedMomentsMenu: some View {
        if savedMomentStore.hasMoments(for: video.id) {
            Button {
                savedMomentsVideo = video
            } label: {
                Label("Saved moments", systemImage: "bookmark.fill")
            }
        }
    }

    private var watchURL: URL? {
        URL(string: "https://www.youtube.com/watch?v=\(video.id)")
    }

}

@available(iOS 17.0, *)
private struct VideoContextMenuModifier: ViewModifier {
    let video: Video
    let previewBranding: DeArrowVideoViewModel?
    let offersPlayNext: Bool
    let onPlay: (() -> Void)?
    let onRemoveFromUpNext: (() -> Void)?
    let onOpenChannel: (() -> Void)?

    @Environment(PlayerStateManager.self) private var player
    @Environment(AppErrorPresenter.self) private var errorPresenter
    @State private var downloadSheet: DownloadSheet?
    @State private var addToPlaylistVideo: Video?
    @State private var savedMomentsVideo: Video?
    @State private var downloadModel: PlayerActionsModel?
    @State private var showingDownloadDetails = false

    func body(content: Content) -> some View {
        content
            .contextMenu {
                menuContent
            } preview: {
                VideoContextPreview(video: video, branding: previewBranding)
            }
            .sheet(item: $downloadSheet) { sheet in
                switch sheet {
                case .share(let url):
                    ActivityShareSheet(activityItems: [url])
                case .export(let url):
                    DownloadedFileExportPicker(fileURL: url) { downloadSheet = nil }
                }
            }
            .sheet(item: $addToPlaylistVideo) { video in
                AddToPlaylistSheet(video: video)
            }
            .sheet(item: $savedMomentsVideo) { video in
                SavedMomentsSheet(video: video) { selectedVideo in
                    let preservesPlaylist = player.activePlaylist != nil
                        && player.queue.items.contains(where: { $0.id == selectedVideo.id })
                    player.load(selectedVideo, skipRecommendations: preservesPlaylist)
                }
            }
            .sheet(isPresented: $showingDownloadDetails) {
                DownloadDetailsSheet(video: video, onDownload: startDownload)
            }
            .onChange(of: downloadModel?.downloadError?.id) { _, _ in
                guard let error = downloadModel?.downloadError else { return }
                errorPresenter.present(error)
            }
    }

    @ViewBuilder
    private var menuContent: some View {
        VideoActionsContent(
            video: video,
            offersPlay: true,
            onPlay: onPlay,
            offersPlayNext: offersPlayNext,
            onRemoveFromUpNext: onRemoveFromUpNext,
            onOpenChannel: onOpenChannel,
            onDownload: startDownload,
            onShowDownloadDetails: { showingDownloadDetails = true },
            downloadSheet: $downloadSheet,
            addToPlaylistVideo: $addToPlaylistVideo,
            savedMomentsVideo: $savedMomentsVideo
        )
    }

    private func startDownload(_ quality: VideoQuality) {
        let model = downloadModel ?? PlayerActionsModel()
        downloadModel = model
        model.startDownload(video, quality: quality)
    }
}

@available(iOS 17.0, *)
extension View {
    func videoContextMenu(
        video: Video,
        previewBranding: DeArrowVideoViewModel? = nil,
        offersPlayNext: Bool = false,
        onPlay: (() -> Void)? = nil,
        onRemoveFromUpNext: (() -> Void)? = nil,
        onOpenChannel: (() -> Void)? = nil
    ) -> some View {
        modifier(VideoContextMenuModifier(
            video: video,
            previewBranding: previewBranding,
            offersPlayNext: offersPlayNext,
            onPlay: onPlay,
            onRemoveFromUpNext: onRemoveFromUpNext,
            onOpenChannel: onOpenChannel
        ))
    }
}
