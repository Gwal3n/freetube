import Foundation
import AVFoundation
import OSLog
import SwiftData
import UIKit

/// Single source of truth for playback; injected via the SwiftUI environment.
@available(iOS 17.0, *)
@MainActor
@Observable
final class PlayerStateManager {
    enum LoadState: Equatable {
        case idle
        case resolving
        /// Candidate installed and `play()` issued; waiting for `.readyToPlay`.
        case buffering
        /// File transfer. `progress` is 0…1 when known; `phase` is video/audio/stream.
        case downloading(progress: Double?, phase: String?)
        case readyToPlay
        case failed(String)
    }

    // MARK: - Published state

    private(set) var currentVideo: Video?
    /// Artwork for Now Playing and the player backdrop.
    private(set) var currentArtwork: UIImage?
    var loadState: LoadState = .idle {
        didSet {
            if loadState == .readyToPlay {
                presentPendingSponsorBlockAskIfNeeded()
            }
        }
    }
    /// True from a new video's load until its saved resume position is applied (or skipped).
    @ObservationIgnored var holdsSponsorBlockAskForResume = false
    var isPlaying: Bool = false
    /// True only when the current item reached its natural end and no automatic transition
    /// replaced it.
    var hasEnded: Bool = false
    var elapsed: TimeInterval = 0
    var duration: TimeInterval = 0
    /// Loaded ranges; HLS can leave gaps, so keep each range separate.
    var bufferedRanges: [ClosedRange<TimeInterval>] = []
    /// The current live item's newest contiguous DVR window; it moves as the broadcast advances.
    var liveSeekableRange: ClosedRange<TimeInterval>?
    /// Some HLS items cannot step frames; ready on-demand video falls back to fine seeking.
    var canStepFrameBackward: Bool {
        guard case .readyToPlay = loadState,
              currentVideo?.isLive != true,
              !isAudioOnly,
              player.currentItem != nil,
              duration.isFinite,
              duration > 0 else { return false }
        return (pendingSeekTarget ?? elapsed) > 0
    }

    var canStepFrameForward: Bool {
        guard case .readyToPlay = loadState,
              currentVideo?.isLive != true,
              !isAudioOnly,
              player.currentItem != nil,
              duration.isFinite,
              duration > 0 else { return false }
        return (pendingSeekTarget ?? elapsed) < duration
    }
    var playbackRate: Double
    /// Requested transport rate, capped until a ready item supports fast-forward.
    var effectivePlaybackRate: Double
    var isPreparingFastPlayback = false
    var fastPlaybackPreparation: FastPlaybackLocalFileService.ProgressUpdate?
    var playbackQuality: VideoQuality
    private(set) var sleepTimerOption: SleepTimerOption = .off
    var isAudioOnly: Bool { playbackQuality == .audioOnly }
    var isSwitchingAudioMode = false
    var videoQualityBeforeAudio: VideoQuality
    private(set) var isMuted = false
    var sponsorBlockNotice: SponsorBlockNotice? { sponsorBlockCoordinator.notice }
    var sponsorBlockSegments: [SponsorBlockSegment] { sponsorBlockCoordinator.segments }
    var chapters: [VideoChapter] = []
    var youtubeChapters: [VideoChapter] = []
    /// True when displayed chapters come from SponsorBlock community submissions.
    var usesCommunityChapters = false
    var storyboard: VideoStoryboard?
    var captionTracks: [VideoCaptionTrack] = []
    private(set) var commentsCountText: String?
    var isLoadingMoreRecommendations: Bool { recommendations.isLoadingMore }
    var activePlaylist: Playlist? { playlistContext.playlist }
    var activePlaylistOrigin: PlaylistPlaybackOrigin? { playlistContext.origin }
    /// Increments per video load so late async results cannot attach to another playback.
    private(set) var playbackSessionID = 0
    var isLoadingMorePlaylistVideos: Bool { playlistContext.isLoadingMore }
    var playlistRecommendations: [Video] { recommendations.playlistItems }
    var manualQueue: [Video] { manualQueueController.items }
    var queueNotice: PlayerManualQueueController.Notice? { manualQueueController.notice }
    /// Display-correct dimensions reported by AVPlayerItem after its tracks become ready.
    var videoPresentationSize: CGSize = .zero
    /// Consumed by PlayerSurface to end an automatic PiP session.
    private(set) var pipDismissalRequest = 0
    /// Consumed by `SwiftUIPlayerContainer` to expand after staging its artwork.
    var playerExpansionRequest = 0
    /// Consumed by the container for its video-only collapse transition.
    var playerCollapseRequest = 0
    @ObservationIgnored var pendingCollapseCompletion: (sessionID: Int, action: () -> Void)?
    /// Width of the in-app floating video; optionally restored between launches.
    var floatingMiniPlayerWidth: CGFloat = 216
    /// Screen-space frame of the thumbnail that started the expansion.
    var launchSourceFrame: CGRect?
    @ObservationIgnored var pendingLaunchSource: (videoID: String, frame: CGRect)?
    var miniPlayerVisible: Bool = false
    var fullScreenPresented: Bool = false
    /// While set, the container's global drag pauses for a panel's vertical gestures.
    var activePanel: PlayerPanel?
    /// The one sheet the expanded player is showing. Presented by `FullScreenPlayer`.
    var activeSheet: PlayerSheet?
    /// Bottom edge of the visible video surface in expanded-player coordinates.
    var expandedPlayerSurfaceHeight: CGFloat = 0
    var playerPanelAtTop: Bool = true
    /// Disabled while in-place portrait fullscreen owns the whole viewport.
    var playerPresentationGestureEnabled: Bool = true
    /// In-place portrait fullscreen, which extends the player under the status bar.
    var portraitPlayerFullscreenActive: Bool = false
    /// True after the container accepted a downward collapse drag.
    var playerPresentationGestureActive: Bool = false
    /// The video surface owns the touch while hold-for-speed is active.
    var playerHoldGestureActive: Bool = false

    func removeFromUpNext(videoID: String) {
        if activePlaylist != nil {
            recommendations.removeFromPlaylistItems(videoID: videoID)
        } else if let index = queue.items.firstIndex(where: { $0.id == videoID }),
                  index != queue.currentIndex {
            queue.remove(at: index)
        }
    }

    func presentChannelPreview(id: String, name: String, thumbnailURL: URL? = nil) {
        let trimmedID = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedID.isEmpty else { return }
        activeSheet = .channelPreview(ChannelPreviewRequest(
            id: trimmedID,
            name: name.trimmingCharacters(in: .whitespacesAndNewlines),
            thumbnailURL: thumbnailURL
        ))
    }

    func clearLiveChatSession() {
        LiveChatStore.shared.clear()
        if activePanel == .liveChat { activePanel = nil }
    }

    /// Opens a panel, or closes it when it is the one already open.
    func togglePanel(_ panel: PlayerPanel) {
        activePanel = activePanel == panel ? nil : panel
    }

    // MARK: - AVPlayer

    /// `AVQueuePlayer` so the queue can preload items. Load via `swap(to:)`:
    /// `replaceCurrentItem` is a no-op on an empty queue.
    let player = AVQueuePlayer()

    // MARK: - Collaborators

    let queue: QueueManager
    let resolver: any PlaybackResolving
    let itemFactory = PlaybackItemFactory()
    @ObservationIgnored let fastPlaybackCandidatePreparer = PlayerFastPlaybackCandidatePreparer()
    let preparationGate = PlayerItemPreparationGate()
    let readinessGate = PlayerItemReadinessGate()
    let sponsorBlockCoordinator: PlayerSponsorBlockCoordinator
    private let manualQueueController = PlayerManualQueueController()
    let recommendations: PlayerRecommendationController
    let playlistContext: PlayerPlaylistContext
    let preferences: UserPreferences
    let log = AppLog(subsystem: "com.leshko.freetube", category: "PlayerStateManager")

    /// False for curated queues; true for standalone loads that auto-fill Up Next.
    var queueAcceptsRecommendations = true

    var playbackHistory = PlayerPlaybackHistory()
    private let watchHistory = PlayerWatchHistoryTracker()

    var canPlayPrevious: Bool { playbackHistory.canMoveBackward }
    var canPlayNext: Bool {
        playbackHistory.hasForwardEntry
            || !manualQueue.isEmpty
            || queue.availableUpcomingCount(limit: 1) > 0
    }

    @ObservationIgnored let observations = PlayerObservationStore()
    weak var acceptedStreamItem: AVPlayerItem?
    var acceptedStreamStrategy: PlaybackStrategy?
    /// One post-start recovery pass per video.
    var didAttemptPlaybackRecovery = false
    /// Transport intent, independent of AVPlayer pausing a failed item.
    var wantsPlayback = false

    var itemLoadStartedAt: Date?
    let itemDiagnostics = PlayerItemDiagnostics()
    @ObservationIgnored var fastPlayback = PlayerFastPlaybackState()
    var pendingSeekTarget: TimeInterval?
    /// The active track's cadence; HLS may not expose one, so seeking assumes 30 fps.
    @ObservationIgnored var observedFrameRate: (item: AVPlayerItem, fps: Double)?
    var seekRequestID = 0
    var audioModeSwitchGeneration = 0
    var resumeAfterAudioSwitch: Bool?
    private var sleepTimerTask: Task<Void, Never>?
    var audioInterruptionObserver: NSObjectProtocol?
    var interruptedPlaybackSessionID: Int?
    init(
        queue: QueueManager,
        resolver: any PlaybackResolving,
        sponsorBlockService: any SponsorBlockServicing,
        videoService: any VideoServicing,
        playlistService: any PlaylistServicing,
        preferences: UserPreferences
    ) {
        self.queue = queue
        self.resolver = resolver
        self.sponsorBlockCoordinator = PlayerSponsorBlockCoordinator(service: sponsorBlockService)
        self.recommendations = PlayerRecommendationController(
            queue: queue, videoService: videoService, preferences: preferences
        )
        self.playlistContext = PlayerPlaylistContext(queue: queue, service: playlistService)
        self.preferences = preferences
        self.playbackRate = PlaybackSpeedPresets.bounded(preferences.defaultPlaybackRate)
        self.effectivePlaybackRate = PlaybackSpeedPresets.supportedRate(preferences.defaultPlaybackRate, canPlayFastForward: false)
        FastPlaybackLocalFileService.removeOrphansAtLaunch()
        self.playbackQuality = preferences.preferredQuality
        self.videoQualityBeforeAudio = preferences.preferredQuality == .audioOnly
            ? .auto : preferences.preferredQuality
        if preferences.rememberFloatingPlayerPlacement {
            let savedWidth = preferences.savedFloatingPlayerWidth
            self.floatingMiniPlayerWidth = savedWidth.isFinite
                ? min(420, max(120, CGFloat(savedWidth))) : 216
        }
        // Keep the ended item for replay; the queue advances manually.
        player.actionAtItemEnd = .pause
        // No automatic HLS caption selection.
        player.appliesMediaSelectionCriteriaAutomatically = false
        player.audiovisualBackgroundPlaybackPolicy = .continuesIfPossible
        // Required for calling `play()` before readiness.
        player.automaticallyWaitsToMinimizeStalling = true
        player.defaultRate = Float(effectivePlaybackRate)
        installObservers()
    }

    func tearDownObservers() {
        resetFastPlaybackState()
        setSleepTimer(.off)
        playerPresentationTask?.cancel()
        playerPresentationTask = nil
        audioModeSwitchTask?.cancel()
        audioModeSwitchTask = nil
        audioModeSwitchGeneration &+= 1
        isSwitchingAudioMode = false
        resumeAfterAudioSwitch = nil
        observations.clearAll(on: player)
        if let audioInterruptionObserver { NotificationCenter.default.removeObserver(audioInterruptionObserver) }
        audioInterruptionObserver = nil
        interruptedPlaybackSessionID = nil
        acceptedStreamItem = nil
        acceptedStreamStrategy = nil
        didAttemptPlaybackRecovery = false
        wantsPlayback = false
        bufferedRanges = []
        liveSeekableRange = nil
        clearSponsorBlockState()
        clearChapterState()
        clearLiveChatSession()
        storyboard = nil
        captionTracks = []
        commentsCountText = nil
        recommendations.resetPager()
        playlistContext.clear()
        recommendations.clearPlaylistItems()
        videoPresentationSize = .zero
    }

    // MARK: - Public commands

    /// Plays an on-disk file without YouTube resolution (Link downloads / arbitrary local media).
    func loadLocalFile(at fileURL: URL, title: String, source: String?, thumbnailURL: URL?) {
        log.info("loadLocalFile path=\(fileURL.path, privacy: .public) title=\"\(title, privacy: .public)\"")
        playbackSessionID &+= 1
        acceptedStreamItem = nil
        acceptedStreamStrategy = nil
        didAttemptPlaybackRecovery = false
        resetFastPlaybackState()
        if sleepTimerOption == .endOfVideo { setSleepTimer(.off) }
        // Local files pick audio mode by extension.
        playbackQuality = ["m4a", "mp3", "aac", "opus", "ogg", "wav", "flac"]
            .contains(fileURL.pathExtension.lowercased()) ? .audioOnly : .auto
        resolutionTask?.cancel()
        audioModeSwitchTask?.cancel()
        audioModeSwitchGeneration &+= 1
        isSwitchingAudioMode = false
        resumeAfterAudioSwitch = nil
        recommendations.cancel()
        contentPrefetchTask?.cancel()
        clearSponsorBlockState()
        holdsSponsorBlockAskForResume = false
        clearChapterState()
        clearLiveChatSession()
        storyboard = nil
        captionTracks = []
        commentsCountText = nil
        recommendations.resetPager()
        playlistContext.clear()
        recommendations.clearPlaylistItems()
        videoPresentationSize = .zero
        if isPlaying { pause() }
        if !player.items().isEmpty { player.removeAllItems() }

        // Synthetic Video so the existing player chrome works for arbitrary files.
        let synthetic = Video(
            id: "fetch-" + UUID().uuidString,
            title: title,
            channelID: "",
            channelName: source ?? "Link",
            channelThumbnailURL: nil,
            thumbnailURL: thumbnailURL,
            duration: nil,
            viewCount: nil,
            publishedAt: nil,
            descriptionSnippet: nil,
            isLive: false,
            isShort: false
        )
        currentVideo = synthetic
        // URL files stay out of the recommendation queue.
        queueAcceptsRecommendations = false
        presentPlayer(for: synthetic.id, expanded: true)
        elapsed = 0
        duration = 0
        observations.clearLoadedTimeRanges()
        bufferedRanges = []
        liveSeekableRange = nil
        hasEnded = false
        pendingSeekTarget = nil
        seekRequestID += 1
        refreshArtwork(for: synthetic)

        let item = AVPlayerItem(url: fileURL)
        loadItem(item)
        loadState = .readyToPlay
        updateNowPlaying()
        play()
    }

    /// Loads a video. Pass `skipRecommendations` for curated queues; `expandPlayer: false` for auto-advance.
    func load(
        _ video: Video,
        autoplay: Bool = true,
        skipRecommendations: Bool = false,
        expandPlayer: Bool = true,
        recordInPlaybackHistory: Bool = true,
        localFileURL: URL? = nil,
        preservePlaylistPosition: Bool = false
    ) {
        log.info("load(\(video.id, privacy: .public)) autoplay=\(autoplay, privacy: .public) skipRecs=\(skipRecommendations, privacy: .public)")
        if localFileURL == nil, currentVideo?.id == video.id {
            if case .failed = loadState {
                // A second tap retries a failed resolution.
            } else {
                log.info("load: current video selected again; expanding without restarting playback")
                if expandPlayer {
                    presentPlayer(for: video.id, expanded: true)
                }
                return
            }
        }
        playbackSessionID &+= 1
        acceptedStreamItem = nil
        acceptedStreamStrategy = nil
        didAttemptPlaybackRecovery = false
        resetFastPlaybackState()
        log.info("Playback speed for new video: default=\(self.playbackRate, privacy: .public)x")
        if sleepTimerOption == .endOfVideo { setSleepTimer(.off) }
        // Adopt a quality changed in Settings for the next video.
        let preferredQuality = preferences.preferredQuality
        if playbackQuality != preferredQuality {
            playbackQuality = preferredQuality
            if preferredQuality != .audioOnly { videoQualityBeforeAudio = preferredQuality }
        }
        manualQueueController.remove(video.id)
        persistCurrentPlaybackProgress(force: true)
        resolutionTask?.cancel()
        audioModeSwitchTask?.cancel()
        audioModeSwitchGeneration &+= 1
        isSwitchingAudioMode = false
        resumeAfterAudioSwitch = nil
        recommendations.cancel()
        contentPrefetchTask?.cancel()
        clearSponsorBlockState()
        holdsSponsorBlockAskForResume = true
        clearChapterState()
        clearLiveChatSession()
        // Prefetched comments belong to the previous video.
        VideoContentPrefetchStore.shared.invalidateComments(for: video.id)
        storyboard = nil
        captionTracks = []
        commentsCountText = nil
        recommendations.resetPager()
        videoPresentationSize = .zero
        let isPlaylistInterlude = preservePlaylistPosition && skipRecommendations && activePlaylist != nil
        if recordInPlaybackHistory {
            playbackHistory.record(.init(
                video: video,
                skipRecommendations: skipRecommendations,
                preservesPlaylistPosition: isPlaylistInterlude
            ))
        }
        queueAcceptsRecommendations = !skipRecommendations
        if skipRecommendations, activePlaylist != nil {
            recommendations.clearPlaylistItems()
        }
        if !skipRecommendations {
            playlistContext.clear()
            recommendations.clearPlaylistItems()
        }
        // Stop the previous video so its audio does not continue during the new download.
        if isPlaying {
            log.info("load: pausing current playback before resolving new video")
            pause()
        }
        wantsPlayback = autoplay
        if !player.items().isEmpty {
            log.debug("load: clearing AVQueuePlayer items (\(self.player.items().count, privacy: .public) entries)")
            player.removeAllItems()
        }
        currentVideo = video
        watchHistory.reset()
        // Each standalone video gets a fresh recommendation set.
        if skipRecommendations {
            if !isPlaylistInterlude {
                queue.setCurrent(video)
            }
        } else {
            queue.replace(with: [video])
        }
        watchHistory.recordOnOpen(
            video,
            recordsHistory: preferences.recordsWatchHistory,
            addWhenOpened: preferences.addToHistoryWhenOpened,
            playlist: queue.current?.id == video.id ? activePlaylist : nil,
            playlistOrigin: activePlaylistOrigin
        )
        presentPlayer(for: video.id, expanded: expandPlayer)
        loadState = .resolving
        // Clear transport before the new item installs.
        elapsed = 0
        duration = 0
        observations.clearLoadedTimeRanges()
        bufferedRanges = []
        liveSeekableRange = nil
        hasEnded = false
        pendingSeekTarget = nil
        seekRequestID += 1
        refreshArtwork(for: video)
        loadSponsorBlockSegments(for: video.id)
        resolutionTask = Task { [weak self] in
            await self?.resolveAndPlay(
                video: video,
                autoplay: autoplay,
                skipRecommendations: skipRecommendations,
                localFileURL: localFileURL
            )
        }
    }

    /// Replaces metadata without restarting stream resolution.
    func enrichCurrentVideo(with video: Video) {
        guard currentVideo?.id == video.id else { return }
        currentVideo = video
        queue.updateVideo(video)
        playbackHistory.updateCurrentVideo(video)
        refreshArtwork(for: video)
        watchHistory.updateMetadataIfRecorded(video, recordsHistory: preferences.recordsWatchHistory)
        updateNowPlaying()
    }

    /// Applies ancillary metadata while it still matches the selected video.
    func installVideoDetails(_ info: VideoInfo, for videoID: String) {
        guard let current = currentVideo, current.id == videoID else { return }
        if !info.video.title.isEmpty,
           (current.title == "YouTube video" || current.title.isEmpty || current.channelID.isEmpty) {
            // Keep the title the playback response supplied.
            let needsTitle = current.title == "YouTube video" || current.title.isEmpty
            enrichCurrentVideo(with: Video(
                id: current.id,
                title: needsTitle ? info.video.title : current.title,
                channelID: info.video.channelID.isEmpty ? current.channelID : info.video.channelID,
                channelName: info.video.channelName.isEmpty ? current.channelName : info.video.channelName,
                channelThumbnailURL: info.video.channelThumbnailURL ?? current.channelThumbnailURL,
                thumbnailURL: current.thumbnailURL ?? info.video.thumbnailURL,
                duration: current.duration ?? info.video.duration,
                viewCount: current.viewCount ?? info.video.viewCount,
                publishedAt: current.publishedAt ?? info.video.publishedAt,
                publishedRelative: current.publishedRelative ?? info.video.publishedRelative,
                descriptionSnippet: info.descriptionText ?? current.descriptionSnippet,
                isLive: current.isLive || info.video.isLive,
                isShort: current.isShort || info.video.isShort
            ))
        } else if info.video.isLive && !current.isLive {
            enrichCurrentVideo(with: current.markedLive())
        }
        if !info.chapters.isEmpty {
            youtubeChapters = info.chapters
            updateDisplayedChapters()
        }
        if let resolvedStoryboard = info.storyboard {
            storyboard = resolvedStoryboard
        }
        if let count = info.commentsCountText, !count.isEmpty {
            commentsCountText = count
        }
    }

    var resolutionTask: Task<Void, Never>?
    var audioModeSwitchTask: Task<Void, Never>?
    var contentPrefetchTask: Task<Void, Never>?
    var playerPresentationTask: Task<Void, Never>?

    func play() {
        if hasEnded {
            replay()
            return
        }
        log.info("play()")
        wantsPlayback = true
        AudioSessionConfigurator.configure(
            allowMixing: preferences.allowAudioMixing,
            activate: true
        )
        applyEffectivePlaybackRate()
        player.play()
        isPlaying = true
        // `play()` starts at the base rate; apply a temporary hold speed afterwards.
        if fastPlayback.temporaryRate != nil, player.currentItem?.status == .readyToPlay {
            player.rate = Float(effectivePlaybackRate)
        }
        if isSwitchingAudioMode, resumeAfterAudioSwitch != nil {
            resumeAfterAudioSwitch = true
        }
        if fastPlayback.isInstalling { fastPlayback.resumeAfterSwitch = true }
        publishNowPlayingWhenAlone()
        reconcilePlaybackRate()
    }

    /// Retries resolution for the current video, keeping the queue and presentation.
    func retryFailedPlayback() {
        guard case .failed = loadState,
              let video = currentVideo, !video.id.hasPrefix("fetch-") else { return }

        playbackSessionID &+= 1
        let recovery = playbackRecovery(for: video, excluding: nil, resumeFromHistoryIfUnstarted: true)
        log.info("Retrying failed playback for \(video.id, privacy: .public)")
        resolutionTask?.cancel()
        cancelFastPlaybackPreparation()
        acceptedStreamItem = nil
        acceptedStreamStrategy = nil
        didAttemptPlaybackRecovery = false
        wantsPlayback = true
        player.pause()
        isPlaying = false
        player.removeAllItems()
        loadState = .resolving
        updateNowPlaying()

        resolutionTask = Task { [weak self] in
            await StreamURLCache.shared.removeAll(videoID: video.id)
            guard !Task.isCancelled, let self,
                  self.playbackSessionID == recovery.sessionID,
                  self.currentVideo?.id == video.id else { return }
            await self.resolveAndPlay(video: video, autoplay: false, recovery: recovery)
        }
    }

    func pause() {
        log.info("pause()")
        wantsPlayback = false
        interruptedPlaybackSessionID = nil
        player.pause()
        isPlaying = false
        if isSwitchingAudioMode, resumeAfterAudioSwitch != nil {
            resumeAfterAudioSwitch = false
        }
        if fastPlayback.isInstalling { fastPlayback.resumeAfterSwitch = false }
        persistCurrentPlaybackProgress(force: true)
    }

    /// The transport intent while a stream resolves or buffers.
    var showsPlayingState: Bool {
        switch loadState {
        case .resolving, .buffering:
            return wantsPlayback
        case .idle, .downloading, .readyToPlay, .failed:
            return isPlaying
        }
    }

    func togglePlayPause() {
        log.info("togglePlayPause() (isPlaying=\(self.isPlaying, privacy: .public) wantsPlayback=\(self.wantsPlayback, privacy: .public))")
        showsPlayingState ? pause() : play()
    }

    func requestInlinePlaybackRestoration() {
        pipDismissalRequest &+= 1
    }

    /// Restarts the current item without resolving its stream again.
    func replay() {
        guard player.currentItem != nil else { return }
        log.info("replay()")
        wantsPlayback = true
        hasEnded = false
        seek(to: 0, resumeAfterEnded: false)
        player.play()
        isPlaying = true
        publishNowPlayingWhenAlone()
        reconcilePlaybackRate()
    }

    /// Plays a search result next without interrupting playback.
    func enqueueNext(_ video: Video) {
        guard let currentVideo,
              manualQueueController.enqueueNext(video, currentVideoID: currentVideo.id) else { return }
        log.info("Queued \(video.id, privacy: .public) to play next")
    }

    func enqueue(_ video: Video) {
        guard manualQueueController.enqueue(video, currentVideoID: currentVideo?.id) else { return }
        log.info("Added \(video.id, privacy: .public) to manual queue")
    }

    /// Plays a queue choice, keeping a playlist interlude's position.
    func playManualQueueItem(_ video: Video, expandPlayer: Bool = true) {
        guard manualQueue.contains(where: { $0.id == video.id }) else { return }
        manualQueueController.remove(video.id)
        let interruptsPlaylist = activePlaylist != nil
        if interruptsPlaylist {
            log.info("Playing manual queue interlude; preserving playlist index=\(self.queue.currentIndex, privacy: .public)")
        }
        load(
            video,
            skipRecommendations: interruptsPlaylist,
            expandPlayer: expandPlayer,
            preservePlaylistPosition: interruptsPlaylist
        )
    }

    func removeFromManualQueue(videoID: String) {
        manualQueueController.remove(videoID)
    }

    func removeFromManualQueueWithUndo(videoID: String) {
        manualQueueController.removeWithUndo(videoID)
    }

    func clearManualQueue() {
        manualQueueController.clear()
    }

    func clearManualQueueWithUndo() {
        manualQueueController.clearWithUndo()
    }

    func moveManualQueue(fromOffsets offsets: IndexSet, toOffset destination: Int) {
        manualQueueController.move(fromOffsets: offsets, toOffset: destination)
    }

    func showQueueNotice(message: String, undoAction: (() -> Void)? = nil, haptic: Bool = true) {
        manualQueueController.showNotice(message: message, undoAction: undoAction, haptic: haptic)
    }

    func undoQueueNotice() {
        manualQueueController.undoNotice()
    }

    func toggleMute() {
        isMuted.toggle()
        player.isMuted = isMuted
        log.info("Player muted=\(self.isMuted, privacy: .public)")
    }

    /// Sets this player's volume; unmutes when raised above zero.
    func setPlaybackVolume(_ volume: Float) {
        let boundedVolume = min(1, max(0, volume))
        player.volume = boundedVolume
        if isMuted && boundedVolume > 0 {
            isMuted = false
            player.isMuted = false
        }
    }

    var isLoopingCurrentVideo: Bool {
        queue.repeatMode == .one
    }

    func toggleLoopCurrentVideo() {
        queue.repeatMode = queue.repeatMode == .one ? .off : .one
        log.info("Loop current video=\(self.queue.repeatMode == .one, privacy: .public)")
    }

    /// Stops playback after a duration or at the end of the current video.
    func setSleepTimer(_ option: SleepTimerOption) {
        sleepTimerTask?.cancel()
        sleepTimerTask = nil
        sleepTimerOption = currentVideo == nil ? .off : option
        guard let duration = sleepTimerOption.duration else { return }
        sleepTimerTask = Task { [weak self] in
            try? await Task.sleep(for: duration)
            guard !Task.isCancelled, let self, self.sleepTimerOption == option else { return }
            self.pause()
            self.setSleepTimer(.off)
        }
    }

    func dismiss() {
        log.info("dismiss()")
        interruptedPlaybackSessionID = nil
        acceptedStreamItem = nil
        acceptedStreamStrategy = nil
        didAttemptPlaybackRecovery = false
        wantsPlayback = false
        resetFastPlaybackState()
        setSleepTimer(.off)
        persistCurrentPlaybackProgress(force: true)
        resolutionTask?.cancel()
        resolutionTask = nil
        audioModeSwitchTask?.cancel()
        audioModeSwitchTask = nil
        audioModeSwitchGeneration &+= 1
        isSwitchingAudioMode = false
        resumeAfterAudioSwitch = nil
        playerPresentationTask?.cancel()
        playerPresentationTask = nil
        pendingLaunchSource = nil
        launchSourceFrame = nil
        recommendations.cancel()
        contentPrefetchTask?.cancel()
        contentPrefetchTask = nil
        clearSponsorBlockState()
        clearChapterState()
        clearLiveChatSession()
        activeSheet = nil
        storyboard = nil
        captionTracks = []
        recommendations.resetPager()
        playlistContext.clear()
        playbackSessionID &+= 1
        recommendations.clearPlaylistItems()
        pause()
        miniPlayerVisible = false
        fullScreenPresented = false
        activePanel = nil
        expandedPlayerSurfaceHeight = 0
        playerPanelAtTop = true
        playerPresentationGestureEnabled = true
        portraitPlayerFullscreenActive = false
        playerPresentationGestureActive = false
        playerHoldGestureActive = false
        currentVideo = nil
        loadState = .idle
        hasEnded = false
        player.removeAllItems()
        if let localFileURL = fastPlayback.localFileURL {
            fastPlayback.localFileURL = nil
            FastPlaybackLocalFileService.remove(localFileURL)
        }
        observations.clearLoadedTimeRanges()
        bufferedRanges = []
        liveSeekableRange = nil
        playbackHistory.reset()
        NowPlayingCenter.clear()
    }

    func finishPlaybackSetup(video: Video, skipRecommendations: Bool) {
        log.info("resolveAndPlay: finished happy-path for \(video.id, privacy: .public)")
        // Recommendation fill via /next; skip only for Play all / Shuffle all.
        if !skipRecommendations || activePlaylist != nil {
            scheduleRecommendationFill(for: video)
        }
    }

    func scheduleRecommendationFill(for seed: Video) {
        recommendations.scheduleFill(
            for: seed,
            isCurrent: { [weak self] in self?.currentVideo?.id == seed.id },
            isPlaylistActive: { [weak self] in self?.activePlaylist != nil },
            onDetails: { [weak self] info in self?.installVideoDetails(info, for: seed.id) }
        )
    }

    func fillQueueWithRecommendations(for seed: Video) async {
        await recommendations.fill(
            for: seed,
            isCurrent: { [weak self] in self?.currentVideo?.id == seed.id },
            isPlaylistActive: { [weak self] in self?.activePlaylist != nil },
            onDetails: { [weak self] info in self?.installVideoDetails(info, for: seed.id) }
        )
    }

    var canLoadMoreRecommendations: Bool {
        recommendations.canLoadMore
    }

    func loadMoreRecommendations() async {
        await recommendations.loadMore(
            currentVideoID: { [weak self] in self?.currentVideo?.id },
            isPlaylistActive: { [weak self] in self?.activePlaylist != nil }
        )
    }

    // MARK: - Resume position

    /// Applies unfinished, meaningful progress; the last 30 seconds count as finished.
    func applyStoredResumePosition(
        _ progress: (position: TimeInterval, duration: TimeInterval)?,
        for video: Video
    ) {
        guard let position = storedResumePosition(progress, for: video) else { return }
        log.info("Resuming \(video.id, privacy: .public) at \(position, privacy: .public)s")
        seek(to: position)
    }

    func storedResumePosition(
        _ progress: (position: TimeInterval, duration: TimeInterval)?,
        for video: Video
    ) -> TimeInterval? {
        watchHistory.resumePosition(
            progress,
            for: video.id,
            currentVideoID: currentVideo?.id,
            duration: duration,
            recordsProgress: preferences.recordsWatchProgress
        )
    }

    /// Saves progress at most every ten seconds, plus forced saves.
    func persistCurrentPlaybackProgress(force: Bool) {
        let video = currentVideo
        watchHistory.persist(
            video: video,
            elapsed: elapsed,
            duration: duration,
            force: force,
            recordsHistory: preferences.recordsWatchHistory,
            recordsProgress: preferences.recordsWatchProgress,
            playlist: queue.current?.id == video?.id ? activePlaylist : nil,
            playlistOrigin: activePlaylistOrigin
        )
    }

    func accumulateHistoryPlaybackTime() {
        watchHistory.accumulatePlaybackTime(
            isPlaying: player.timeControlStatus == .playing,
            recordsHistory: preferences.recordsWatchHistory
        )
    }

    /// Republish Now Playing when FreeTube is the only audio source.
    private func publishNowPlayingWhenAlone() {
        guard preferences.allowAudioMixing,
              !AVAudioSession.sharedInstance().isOtherAudioPlaying else { return }
        AudioSessionConfigurator.configure(allowMixing: true, activate: true)
        log.info("Publishing Now Playing for FreeTube as the only active audio source")
        updateNowPlaying()
    }

    /// Updates `currentArtwork` from cache, DownloadsStore xattr, then Kingfisher network.
    private func refreshArtwork(for video: Video) {
        currentArtwork = nil
        let immediate = PlayerArtworkResolver.immediateArtwork(for: video)
        if let artwork = immediate.image {
            currentArtwork = artwork
            updateNowPlaying()
        }
        guard immediate.needsNetworkLookup else { return }
        PlayerArtworkResolver.retrieveArtwork(for: video) { [weak self, videoID = video.id] image in
            Task { @MainActor in
                guard let self else { return }
                // Ignore the result if another video started.
                guard self.currentVideo?.id == videoID else { return }
                self.currentArtwork = image
                self.updateNowPlaying()
            }
        }
    }
}
