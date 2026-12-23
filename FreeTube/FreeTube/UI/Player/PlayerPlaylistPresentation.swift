import SwiftUI

/// Places the collapsed playlist dock relative to the current video surface.
@available(iOS 17.0, *)
struct PlayerPlaylistPresentation: View {
    let size: CGSize
    let isLandscape: Bool
    let usesPortraitFullscreen: Bool
    @Binding var expansion: CGFloat

    @Environment(PlayerStateManager.self) private var player
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @ViewBuilder
    var body: some View {
        if player.activePlaylist != nil, !usesPortraitFullscreen, player.activePanel == nil {
            let dockHeight = 60 + PlayerLayoutMetrics.safeAreaInsets.bottom
            PlayerPlaylistDock(isLandscape: isLandscape) {
                withAnimation(reduceMotion ? nil : InterfaceMotion.content) {
                    player.activePanel = .playlist
                    expansion = 0
                }
            }
            .frame(
                width: isLandscape ? 46 : size.width,
                height: isLandscape ? 46 : dockHeight
            )
            .offset(y: isLandscape ? (size.height - 46) / 2 : size.height - dockHeight)
            .transition(.opacity)
        }
    }
}
