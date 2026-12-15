import CoreGraphics
import Foundation

@available(iOS 17.0, *)
extension PlayerStateManager {
    /// A video ID guards against a stale row gesture launching another item.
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

    /// Runs the completion after a deadline, not only on the animation callback.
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
        completion.action()
    }

    func resizeFloatingMiniPlayer(to width: CGFloat, persist: Bool = true) {
        guard width.isFinite else { return }
        floatingMiniPlayerWidth = width
        if persist, preferences.rememberFloatingPlayerPlacement {
            preferences.savedFloatingPlayerWidth = Double(width)
        }
    }

    /// Stages a real starting frame; actions without a thumbnail fall back to the window.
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
