import SwiftUI

@available(iOS 17.0, *)
struct VideoActionsMenu<MenuLabel: View>: View {
    let video: Video
    var offersPlayNext = true
    var onPlay: (() -> Void)?
    var onRemoveFromUpNext: (() -> Void)?
    var onOpenChannel: (() -> Void)?
    var onMarkComplete: (() -> Void)?
    var onRemoveFromHistory: (() -> Void)?
    var onRemoveFromCarousel: (() -> Void)?
    let primaryAction: () -> Void
    let label: () -> MenuLabel

    @Environment(PlayerStateManager.self) private var player
    @Environment(AppErrorPresenter.self) private var errorPresenter
    @State private var downloadSheet: DownloadSheet?
    @State private var addToPlaylistVideo: Video?
    @State private var savedMomentsVideo: Video?
    @State private var downloadModel: PlayerActionsModel?
    @State private var showingDownloadDetails = false

    init(
        video: Video,
        offersPlayNext: Bool = true,
        onPlay: (() -> Void)? = nil,
        onRemoveFromUpNext: (() -> Void)? = nil,
        onOpenChannel: (() -> Void)? = nil,
        onMarkComplete: (() -> Void)? = nil,
        onRemoveFromHistory: (() -> Void)? = nil,
        onRemoveFromCarousel: (() -> Void)? = nil,
        primaryAction: @escaping () -> Void,
        @ViewBuilder label: @escaping () -> MenuLabel
    ) {
        self.video = video
        self.offersPlayNext = offersPlayNext
        self.onPlay = onPlay
        self.onRemoveFromUpNext = onRemoveFromUpNext
        self.onOpenChannel = onOpenChannel
        self.onMarkComplete = onMarkComplete
        self.onRemoveFromHistory = onRemoveFromHistory
        self.onRemoveFromCarousel = onRemoveFromCarousel
        self.primaryAction = primaryAction
        self.label = label
    }

    var body: some View {
        Menu {
            menuContent
        } label: {
            label()
        } primaryAction: {
            primaryAction()
        }
        .buttonStyle(.plain)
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
            onPlay: onPlay ?? primaryAction,
            offersPlayNext: offersPlayNext,
            onRemoveFromUpNext: onRemoveFromUpNext,
            onOpenChannel: onOpenChannel,
            onDownload: startDownload,
            onShowDownloadDetails: { showingDownloadDetails = true },
            downloadSheet: $downloadSheet,
            addToPlaylistVideo: $addToPlaylistVideo,
            savedMomentsVideo: $savedMomentsVideo
        )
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

    private func startDownload(_ quality: VideoQuality) {
        let model = downloadModel ?? PlayerActionsModel()
        downloadModel = model
        model.startDownload(video, quality: quality)
    }
}
