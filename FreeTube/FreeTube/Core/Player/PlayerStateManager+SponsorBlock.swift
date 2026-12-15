import AVFoundation
import Foundation
import OSLog

/// SponsorBlock commands and chapter presentation for the shared player.
@available(iOS 17.0, *)
extension PlayerStateManager {
    // MARK: - Notice commands

    func undoSponsorBlockSkip() {
        guard let notice = sponsorBlockNotice else { return }
        sponsorBlockCoordinator.dismissNotice()
        seek(to: notice.originalStartTime, rearmSponsorBlock: false)
    }

    func confirmSponsorBlockSkip() {
        guard let notice = sponsorBlockNotice,
              case .prompt(let endTime) = notice.kind else { return }
        sponsorBlockCoordinator.dismissNotice()
        seek(to: endTime)
    }

    func dismissSponsorBlockNotice() {
        sponsorBlockCoordinator.dismissNotice()
    }

    // MARK: - Segment lifecycle

    func loadSponsorBlockSegments(for videoID: String) {
        guard preferences.sponsorBlockEnabled else { return }
        if preferences.isSponsorBlockWhitelisted(channelID: currentVideo?.channelID) {
            clearSponsorBlockState()
            return
        }
        let categories = preferences.sponsorBlockCategories
        guard !categories.isEmpty else { return }
        sponsorBlockCoordinator.loadSegments(
            for: videoID,
            categories: categories,
            isCurrent: { [weak self] in self?.currentVideo?.id == videoID },
            onLoaded: { [weak self] segments in
                self?.installSponsorBlockObservers(for: segments)
            }
        )
    }

    private func installSponsorBlockObservers(for segments: [SponsorBlockSegment]) {
        let installation = sponsorBlockCoordinator.installSegments(
            segments,
            on: player,
            elapsed: elapsed,
            preferences: preferences,
            onEntry: { [weak self] in self?.handleSponsorBlockSegment($0) }
        )
        updateDisplayedChapters()

        if let current = installation.current {
            handleSponsorBlockSegment(current, enteredAt: elapsed)
        }

        if let highlight = installation.highlight, sponsorBlockNotice == nil {
            showSponsorBlockNotice(SponsorBlockNotice(
                category: .highlight,
                originalStartTime: elapsed,
                kind: .prompt(endTime: highlight.startTime)
            ))
        }
    }

    private func shouldObserveSponsorBlockSegment(_ segment: SponsorBlockSegment) -> Bool {
        sponsorBlockCoordinator.shouldObserve(
            segment,
            behavior: preferences.sponsorBlockBehavior(for: segment.category),
            minimumSkipSeconds: preferences.sponsorBlockMinimumSkipSeconds
        )
    }

    func handleSponsorBlockSegment(at time: TimeInterval) {
        guard let segment = sponsorBlockSegments.first(where: {
            shouldObserveSponsorBlockSegment($0)
                && time >= $0.startTime - 0.5
                && time < $0.endTime - 0.1
        }) else { return }
        handleSponsorBlockSegment(segment, enteredAt: time)
    }

    private func handleSponsorBlockSegment(
        _ segment: SponsorBlockSegment,
        enteredAt explicitEntryTime: TimeInterval? = nil
    ) {
        let currentTime = explicitEntryTime ?? player.currentTime().seconds
        guard let undoPosition = sponsorBlockCoordinator.claimSkip(
            for: segment,
            enteredAt: currentTime,
            isEnabled: preferences.sponsorBlockEnabled,
            hasVideo: currentVideo != nil,
            behavior: preferences.sponsorBlockBehavior(for: segment.category),
            minimumSkipSeconds: preferences.sponsorBlockMinimumSkipSeconds
        ) else { return }
        sponsorBlockCoordinator.cancelNoticeDismissal()

        log.info("SponsorBlock skipping category=\(segment.category.rawValue, privacy: .public) duration=\(segment.endTime - segment.startTime, privacy: .public)s")
        seek(to: segment.endTime)
        showSponsorBlockNotice(SponsorBlockNotice(
            category: segment.category,
            originalStartTime: undoPosition,
            kind: .skipped
        ))
    }

    private func showSponsorBlockNotice(_ notice: SponsorBlockNotice) {
        let seconds = min(max(preferences.sponsorBlockNoticeSeconds, 1), 15)
        switch notice.kind {
        case .prompt:
            sponsorBlockCoordinator.deferAskNotice(notice)
            presentPendingSponsorBlockAskIfNeeded()
        case .skipped:
            sponsorBlockCoordinator.showNotice(notice, for: seconds)
        }
    }

    func presentPendingSponsorBlockAskIfNeeded() {
        guard case .readyToPlay = loadState, !holdsSponsorBlockAskForResume else { return }
        let seconds = min(max(preferences.sponsorBlockNoticeSeconds, 1), 15)
        _ = sponsorBlockCoordinator.presentPendingAskIfNeeded(
            for: seconds,
            position: pendingSeekTarget ?? elapsed
        )
    }

    func releaseSponsorBlockAskAfterResume() {
        holdsSponsorBlockAskForResume = false
        presentPendingSponsorBlockAskIfNeeded()
    }

    func clearSponsorBlockCache() {
        sponsorBlockCoordinator.clearCache()
    }

    func clearSponsorBlockState() {
        sponsorBlockCoordinator.clear(on: player)
        usesCommunityChapters = false
        updateDisplayedChapters()
    }

    // MARK: - Chapters

    func clearChapterState() {
        youtubeChapters = []
        sponsorBlockCoordinator.clearCommunityChapters()
        usesCommunityChapters = false
        chapters = []
    }

    func updateDisplayedChapters() {
        let communityChapters = sponsorBlockCoordinator.communityChapters
        usesCommunityChapters = !communityChapters.isEmpty
        chapters = usesCommunityChapters ? communityChapters : youtubeChapters
    }

}
