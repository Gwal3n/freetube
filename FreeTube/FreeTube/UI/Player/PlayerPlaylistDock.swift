import SwiftUI
import UIKit

/// Collapsed playlist pill beneath the expanded video; opens the playlist browser.
@available(iOS 17.0, *)
struct PlayerPlaylistDock: View {
    @Environment(PlayerStateManager.self) private var player
    let isLandscape: Bool
    let onOpen: () -> Void

    @State private var showsLeaveConfirmation = false

    private var playlist: Playlist? { player.activePlaylist }

    private var isPlayingPlaylistItem: Bool {
        guard let current = player.queue.current else { return false }
        return current.id == player.currentVideo?.id
    }

    var body: some View {
        Group {
            if let playlist {
                dockContent(playlist)
            }
        }
        .confirmationDialog(
            "Leave playlist?",
            isPresented: $showsLeaveConfirmation,
            titleVisibility: .visible
        ) {
            Button("Leave Playlist", role: .destructive) {
                player.leavePlaylist()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The current video will keep playing with regular recommendations.")
        }
    }

    @ViewBuilder
    private func dockContent(_ playlist: Playlist) -> some View {
        Group {
            if isLandscape {
                Button(action: onOpen) {
                    Image(systemName: "list.bullet.rectangle")
                        .font(.title3)
                        .frame(width: 46, height: 46)
                }
                .buttonStyle(ResponsiveButtonStyle())
                .accessibilityLabel("Open playlist, \(playlist.title)")
            } else {
                HStack(spacing: 0) {
                    Button(action: onOpen) {
                        HStack(spacing: 12) {
                            Image(systemName: "list.bullet.rectangle")
                                .font(.title3)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(playlist.title)
                                    .font(.subheadline.weight(.semibold))
                                    .lineLimit(1)
                                Group {
                                    if isPlayingPlaylistItem {
                                        Text("\(player.queue.currentIndex + 1) of \(playlist.videoCount ?? player.queue.items.count)")
                                    } else {
                                        Text("Resumes after queue")
                                    }
                                }
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 8)
                            Image(systemName: "chevron.up")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                        }
                        .padding(.leading, 16)
                        .padding(.trailing, 4)
                        .frame(maxWidth: .infinity)
                        .frame(height: 52)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(ResponsiveButtonStyle())
                    .accessibilityLabel("Open playlist, \(playlist.title)")

                    Button {
                        showsLeaveConfirmation = true
                    } label: {
                        Image(systemName: "xmark")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 44, height: 52)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Leave playlist")
                }
                .padding(.trailing, 8)
                .frame(maxWidth: .infinity)
                .frame(height: 52)
            }
        }
        .background {
            RoundedRectangle(cornerRadius: 17, style: .continuous)
                .fill(Color(uiColor: .systemBackground))
                .allowsHitTesting(false)
        }
        .overlay {
            RoundedRectangle(cornerRadius: 17, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5)
                .allowsHitTesting(false)
        }
        .shadow(color: .black.opacity(0.18), radius: 12, y: 5)
        .padding(.horizontal, isLandscape ? 0 : 16)
        .padding(.bottom, isLandscape ? 0 : PlayerLayoutMetrics.safeAreaInsets.bottom + 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: isLandscape ? .center : .bottom)
    }
}
