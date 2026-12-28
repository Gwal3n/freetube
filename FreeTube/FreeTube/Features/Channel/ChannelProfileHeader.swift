import SwiftUI
import UIKit

import Kingfisher

/// Channel artwork, identity, and the local subscription action.
@available(iOS 17.0, *)
struct ChannelProfileHeader: View {
    let channel: Channel
    let statsText: String
    let headerOffset: CGFloat
    let onToggleSubscribe: () -> Void
    let onManageGroups: () -> Void
    let onUnsubscribe: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var groups = LocalSubscriptionGroupStore.shared
    @State private var showsAvatarViewer = false
    @State private var hidesAvatarForTransition = false
    @State private var avatarFrame = CGRect.zero
    @State private var avatarThumbnail: UIImage?

    var body: some View {
        VStack(spacing: 0) {
            ChannelProfileBanner(
                channel: channel,
                headerOffset: headerOffset,
                height: ChannelProfileMetrics.bannerHeight
            )

            HStack(alignment: .top, spacing: ChannelProfileMetrics.headerRowSpacing) {
                avatar

                VStack(alignment: .leading, spacing: 3) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(channel.name)
                            .appFont(.title3, weight: .bold)
                            .foregroundStyle(.primary)
                            .multilineTextAlignment(.leading)
                            .lineLimit(2)

                        Spacer(minLength: 8)

                        subscribeButton
                    }

                    if let handle = channel.handle, !handle.isEmpty {
                        Text(handle)
                            .appFont(.subheadline)
                            .foregroundStyle(Color.primary.opacity(0.7))
                            .lineLimit(1)
                    }

                    if !statsText.isEmpty {
                        Text(statsText)
                            .appFont(.footnote)
                            .foregroundStyle(Color.primary.opacity(0.5))
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, ChannelProfileMetrics.headerRowInset)
            .padding(.top, 16)
            .padding(.bottom, 18)
        }
    }

    private var avatar: some View {
        Button {
            setAvatarViewerPresented(true)
        } label: {
            avatarImage
                .opacity(hidesAvatarForTransition ? 0 : 1)
        }
        .buttonStyle(ResponsiveButtonStyle())
        .disabled(channel.thumbnailURL == nil)
        .accessibilityLabel("View channel photo")
        .accessibilityHint("Opens the channel photo full screen")
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
            avatarFrame = frame
        }
        .fullScreenCover(isPresented: $showsAvatarViewer) {
            ChannelAvatarViewer(
                channelName: channel.name,
                photoURL: channel.thumbnailURL.map { ChannelAvatarService.highResolutionURL($0) },
                thumbnail: avatarThumbnail,
                sourceFrame: avatarFrame
            ) {
                setAvatarViewerPresented(false)
            }
            .presentationBackground(.clear)
            .interactiveDismissDisabled()
        }
    }

    private func setAvatarViewerPresented(_ presented: Bool) {
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            hidesAvatarForTransition = presented && !reduceMotion
            showsAvatarViewer = presented
        }
    }

    private var avatarImage: some View {
        ZStack {
            Circle().fill(MediaStyle.placeholderFill)
            Text(channel.name.prefix(1).uppercased())
                .font(.title.weight(.semibold))
                .foregroundStyle(Color.primary.opacity(0.7))
            KFImage(channel.thumbnailURL)
                .thumbnail(size: CGSize(
                    width: ChannelProfileMetrics.avatarSize,
                    height: ChannelProfileMetrics.avatarSize
                )) {
                    Color.clear
                }
                .onSuccess { avatarThumbnail = $0.image }
                .resizable()
                .scaledToFill()
                .frame(
                    width: ChannelProfileMetrics.avatarSize,
                    height: ChannelProfileMetrics.avatarSize
                )
        }
        .frame(width: ChannelProfileMetrics.avatarSize, height: ChannelProfileMetrics.avatarSize)
        .clipShape(Circle())
        .overlay(Circle().strokeBorder(Color.primary.opacity(0.12), lineWidth: 1))
    }

    @ViewBuilder
    private var subscribeButton: some View {
        if channel.isSubscribed {
            Menu {
                ForEach(groups.groups) { group in
                    let isMember = group.channelIDs.contains(channel.id)
                    Button {
                        groups.setMember(channel.id, in: group.id, isMember: !isMember)
                    } label: {
                        if isMember {
                            Label(group.name, systemImage: "checkmark")
                        } else {
                            Text(group.name)
                        }
                    }
                    .accessibilityAddTraits(isMember ? .isSelected : [])
                }
                if !groups.groups.isEmpty {
                    Divider()
                }
                Button(action: onManageGroups) {
                    Label("Manage Groups", systemImage: "square.stack.3d.up")
                }
                Divider()
                Button(role: .destructive, action: onUnsubscribe) {
                    Label("Unsubscribe", systemImage: "person.badge.minus")
                }
            } label: {
                subscriptionLabel(showsChevron: true)
            }
            .buttonStyle(ResponsiveButtonStyle())
            .accessibilityLabel("Subscription options")
            .animation(reduceMotion ? nil : InterfaceMotion.quick, value: channel.isSubscribed)
        } else {
            Button(action: onToggleSubscribe) {
                subscriptionLabel(showsChevron: false)
            }
            .buttonStyle(ResponsiveButtonStyle())
            .animation(reduceMotion ? nil : InterfaceMotion.quick, value: channel.isSubscribed)
        }
    }

    private func subscriptionLabel(showsChevron: Bool) -> some View {
        HStack(spacing: 4) {
            Text(channel.isSubscribed ? "Subscribed" : "Subscribe")
            if showsChevron {
                Image(systemName: "chevron.down")
                    .font(.caption2.weight(.semibold))
            }
        }
        .font(.subheadline.weight(.semibold))
        .foregroundStyle(channel.isSubscribed ? Color.secondary : Color.primary)
        .fixedSize(horizontal: true, vertical: false)
        .padding(.vertical, 8)
        .contentShape(Rectangle())
    }
}
