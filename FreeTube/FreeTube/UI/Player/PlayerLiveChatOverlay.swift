import SwiftUI

/// Narrow wrapper so live-chat presentation state stays beside the chapter overlay pattern.
@available(iOS 17.0, *)
struct PlayerLiveChatOverlay: View {
    @Environment(PlayerStateManager.self) private var player
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var model: LiveChatViewModel?

    let videoID: String
    let isLandscape: Bool
    @Binding var expansionProgress: CGFloat
    let expansionTravel: CGFloat

    var body: some View {
        Group {
            if let model {
                LiveChatPanel(
                    model: model,
                    isLandscape: isLandscape,
                    expansionProgress: $expansionProgress,
                    expansionTravel: expansionTravel,
                    onDismiss: {
                        withAnimation(reduceMotion ? nil : InterfaceMotion.content) {
                            player.liveChatPresented = false
                            expansionProgress = 0
                        }
                    }
                )
            }
        }
        .task(id: videoID) {
            let session = LiveChatStore.shared.session(for: videoID)
            model = session
            session.startPolling()
        }
        .onDisappear { LiveChatStore.shared.stopPolling() }
    }
}
