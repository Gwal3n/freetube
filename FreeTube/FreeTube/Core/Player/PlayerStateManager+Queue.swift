import Foundation
import OSLog

@available(iOS 17.0, *)
extension PlayerStateManager {
    // MARK: - Queue navigation

    func playNext() {
        log.info("playNext() — queue size=\(self.queue.items.count, privacy: .public) currentIndex=\(self.queue.currentIndex, privacy: .public)")
        if let item = playbackHistory.moveForward(where: { !VideoBlocklist.shared.blocks($0) }) {
            load(
                item.video,
                skipRecommendations: item.skipRecommendations,
                expandPlayer: false,
                recordInPlaybackHistory: false,
                preservePlaylistPosition: item.preservesPlaylistPosition
            )
            return
        }
        if let next = manualQueue.first(where: { !VideoBlocklist.shared.blocks($0) }) {
            playManualQueueItem(next, expandPlayer: false)
            return
        }
        if let next = nextUnblockedQueueVideo() {
            load(next, skipRecommendations: !queueAcceptsRecommendations, expandPlayer: false)
            return
        }
        // Queue at end: refill from recommendations when accepted and repeat is off.
        guard queueAcceptsRecommendations,
              queue.repeatMode == .off,
              let seed = currentVideo ?? queue.items.last else {
            log.notice("playNext: queue at end, no recs refill (acceptsRecs=\(self.queueAcceptsRecommendations, privacy: .public), repeat=\(String(describing: self.queue.repeatMode), privacy: .public))")
            return
        }
        log.info("playNext: queue at end, refilling recs from seed=\(seed.id, privacy: .public)")
        Task { [weak self] in
            guard let self else { return }
            let countBefore = self.queue.items.count
            await self.fillQueueWithRecommendations(for: seed)
            guard self.queue.items.count > countBefore else {
                self.log.notice("playNext: refill produced no new items, giving up")
                return
            }
            if let next = self.nextUnblockedQueueVideo() {
                self.load(next, skipRecommendations: !self.queueAcceptsRecommendations, expandPlayer: false)
            }
        }
    }

    /// Skips videos blocked after queueing, without changing the current item.
    private func nextUnblockedQueueVideo() -> Video? {
        for _ in 0..<queue.items.count {
            guard let next = queue.advance() else { return nil }
            if !VideoBlocklist.shared.blocks(next) { return next }
        }
        return nil
    }

    func playPrevious() {
        log.info("playPrevious() — history size=\(self.playbackHistory.count, privacy: .public) index=\(self.playbackHistory.currentIndex, privacy: .public)")
        guard playbackHistory.canMoveBackward else {
            log.notice("playPrevious: at start of playback history")
            return
        }
        guard let item = playbackHistory.moveBackward(where: { !VideoBlocklist.shared.blocks($0) })
        else { return }
        load(
            item.video,
            skipRecommendations: item.skipRecommendations,
            expandPlayer: false,
            recordInPlaybackHistory: false,
            preservePlaylistPosition: item.preservesPlaylistPosition
        )
    }

    // MARK: - Playlist context

    func loadPlaylist(
        _ details: PlaylistDetails,
        startAt video: Video,
        shuffled: Bool = false,
        origin: PlaylistPlaybackOrigin = .youtube
    ) {
        let allowed = details.videos.filter { !VideoBlocklist.shared.blocks($0) }
        let videos = shuffled ? allowed.shuffled() : allowed
        guard videos.contains(where: { $0.id == video.id }) else { return }
        queue.isShuffleOn = false
        queue.replace(with: videos)
        if shuffled { queue.isShuffleOn = true }
        load(video, skipRecommendations: true)
        playlistContext.begin(details.playlist, origin: origin, continuationToken: details.continuationToken)
        recommendations.clearPlaylistItems()
    }

    /// Keeps the installed item; only the queue and panel gain context.
    func attachPlaylistFromHistory(
        _ details: PlaylistDetails,
        origin: PlaylistPlaybackOrigin,
        videoID: String,
        playbackSessionID expectedSessionID: Int
    ) {
        guard playbackSessionID == expectedSessionID,
              currentVideo?.id == videoID,
              activePlaylist == nil,
              let index = details.videos.filter({ !VideoBlocklist.shared.blocks($0) })
                .firstIndex(where: { $0.id == videoID }) else { return }
        let visibleVideos = details.videos.filter { !VideoBlocklist.shared.blocks($0) }
        recommendations.cancel()
        recommendations.resetPager()
        recommendations.clearPlaylistItems()
        queue.isShuffleOn = false
        queue.replace(with: visibleVideos, startAt: index)
        if let currentVideo { queue.updateVideo(currentVideo) }
        queueAcceptsRecommendations = false
        playlistContext.begin(details.playlist, origin: origin, continuationToken: details.continuationToken)
        playbackHistory.replaceCurrent(.init(
            video: currentVideo ?? visibleVideos[index],
            skipRecommendations: true,
            preservesPlaylistPosition: false
        ))
        if preferences.recordsWatchHistory {
            Task {
                await PersistenceWriter.shared.updateWatchHistoryPlaylistContext(
                    videoID: videoID,
                    playlistID: details.playlist.id,
                    playlistTitle: details.playlist.title,
                    playlistOrigin: origin
                )
            }
        }
    }

    /// Leaves the playlist without touching the installed item or playhead.
    func leavePlaylist() {
        guard let currentVideo, let playlist = activePlaylist else { return }
        let departedPlaylistID = playlist.id
        log.info("Leaving playlist while continuing (currentVideo.id, privacy: .public)")
        recommendations.cancel()

        let suggestions = playlistRecommendations.filter {
            $0.id != currentVideo.id && !VideoBlocklist.shared.blocks($0)
        }
        playlistContext.clear()
        recommendations.clearPlaylistItems()
        queueAcceptsRecommendations = true
        recommendations.resetPager()
        queue.replace(with: [currentVideo] + suggestions)
        queue.isShuffleOn = false

        playbackHistory.replaceCurrent(.init(
            video: currentVideo,
            skipRecommendations: false,
            preservesPlaylistPosition: false
        ))
        if preferences.recordsWatchHistory {
            Task {
                await PersistenceWriter.shared.updateWatchHistoryPlaylistContext(
                    videoID: currentVideo.id,
                    playlistID: nil,
                    playlistTitle: nil,
                    playlistOrigin: nil,
                    onlyIfCurrentPlaylistID: departedPlaylistID
                )
            }
        }
        scheduleRecommendationFill(for: currentVideo)
    }

    var canLoadMorePlaylistItems: Bool { playlistContext.canLoadMore }

    func loadMorePlaylistItems() async { await playlistContext.loadMore() }

    var isLoadingMoreQueueItems: Bool {
        isLoadingMorePlaylistVideos || isLoadingMoreRecommendations
    }

}
