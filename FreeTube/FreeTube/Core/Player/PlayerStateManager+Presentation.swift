import CoreGraphics
import Foundation

/// Presentation requests and launch frames for the SwiftUI player container.
@available(iOS 17.0, *)
extension PlayerStateManager {
    /// Called by a tapped video row before `load` so the player can grow from that thumbnail.
    /// A video ID guards against a stale row gesture launching a different queued item.
    func prepareLaunch(for videoID: String, from frame: CGRect) {
        guard frame.width > 20, frame.height > 20,
              frame.width.isFinite, frame.height.isFinite,
              frame.origin.x.isFinite, frame.origin.y.isFinite else {
            pendingLaunchSource = nil
            return
        }
        pendingLaunchSource = (videoID, frame)
    }

    func finishLaunchPresentation() {
        launchSourceFrame = nil
    }

    /// Asks the SwiftUI container to collapse the expanded player. Optional `completion` runs
    /// after collapse — but never only on the animation callback. Device logs showed
    /// `.logicallyComplete` stalling for ~10s when a sheet dismiss competed with the spring,
    /// leaving the browse surface up with navigation still pending.
    func requestPlayerCollapse(then completion: (() -> Void)? = nil) {
        guard fullScreenPresented else {
            completion?()
            return
        }
        if let completion {
            let sessionID = playbackSessionID
            pendingCollapseCompletion = (sessionID, completion)
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(550))
                guard let pending = pendingCollapseCompletion,
                      pending.sessionID == sessionID else { return }
                log.notice("Player collapse completion timed out; forcing navigation handoff")
                if fullScreenPresented {
                    fullScreenPresented = false
                }
                finishPlayerCollapse()
            }
        }
        playerCollapseRequest &+= 1
    }

    func finishPlayerCollapse() {
        let completion = pendingCollapseCompletion
        pendingCollapseCompletion = nil
        guard let completion, completion.sessionID == playbackSessionID else { return }
        // Do not require `miniPlayerVisible`. Dropping the callback when the mini-player was
        // briefly torn down mid-collapse stranded channel/playlist navigation with a frozen
        // browse surface and no destination push.
        completion.action()
    }

    func resizeFloatingMiniPlayer(to width: CGFloat, persist: Bool = true) {
        guard width.isFinite else { return }
        floatingMiniPlayerWidth = width
        if persist, preferences.rememberFloatingPlayerPlacement {
            preferences.savedFloatingPlayerWidth = Double(width)
        }
    }

    /// Stages one frame at the tapped thumbnail before expansion. `AVPlayerViewController` does
    /// not reliably participate in a SwiftUI insertion transition; the mounted surface must have
    /// a real starting frame. Actions without a thumbnail retain the floating-window fallback.
    func presentPlayer(for videoID: String, expanded: Bool) {
        playerPresentationTask?.cancel()
        let source = pendingLaunchSource?.videoID == videoID ? pendingLaunchSource?.frame : nil
        pendingLaunchSource = nil
        let wasVisible = miniPlayerVisible
        miniPlayerVisible = true
        guard expanded else {
            launchSourceFrame = nil
            return
        }

        // Already expanded: changing the current item must not replay the presentation animation.
        guard !fullScreenPresented else {
            launchSourceFrame = nil
            return
        }

        launchSourceFrame = source

        if wasVisible && source == nil {
            playerExpansionRequest &+= 1
            return
        }

        fullScreenPresented = false
        playerPresentationTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(16))
            guard !Task.isCancelled,
                  let self,
                  self.miniPlayerVisible,
                  self.currentVideo?.id == videoID else { return }
            self.playerExpansionRequest &+= 1
        }
    }

}
