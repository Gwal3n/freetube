import SwiftUI

import Kingfisher

/// The presentation-only header shown beneath the player surface.
@available(iOS 17.0, *)
struct PlayerMetadataHeader<Actions: View>: View {
    let video: Video
    let fullVideoLabel: SponsorBlockCategory?
    let statsText: String
    let isPlayingOffline: Bool
    let isDetailsExpanded: Bool
    let showsDescription: Bool
    let canOpenChannel: Bool
    let onToggleDetails: () -> Void
    let onOpenChannel: () -> Void
    let actions: Actions
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.appFontPreset) private var fontPreset
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("sponsorBlockColorOverridesJSON") private var sponsorBlockColorOverridesJSON = "{}"
    @State private var showingFullVideoDescription = false
    @State private var subscriptions = LocalSubscriptionStore.shared
    @ScaledMetric(relativeTo: .title3) private var titleLineHeight: CGFloat = 25
    private static var avatarSize: CGFloat { 44 }

    init(
        video: Video,
        fullVideoLabel: SponsorBlockCategory?,
        statsText: String,
        isPlayingOffline: Bool = false,
        isDetailsExpanded: Bool,
        showsDescription: Bool,
        canOpenChannel: Bool,
        onToggleDetails: @escaping () -> Void,
        onOpenChannel: @escaping () -> Void,
        @ViewBuilder actions: () -> Actions
    ) {
        self.video = video
        self.fullVideoLabel = fullVideoLabel
        self.statsText = statsText
        self.isPlayingOffline = isPlayingOffline
        self.isDetailsExpanded = isDetailsExpanded
        self.showsDescription = showsDescription
        self.canOpenChannel = canOpenChannel
        self.onToggleDetails = onToggleDetails
        self.onOpenChannel = onOpenChannel
        self.actions = actions()
    }

    var body: some View {
        DeArrowVideoContent(video: video) { branding in
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .center, spacing: 4) {
                    if showsDescription {
                        Button(action: onToggleDetails) {
                            HStack(alignment: .top, spacing: 0) {
                                HStack(alignment: .firstTextBaseline, spacing: 8) {
                                    title(branding.title(for: video))
                                        .contentTransition(.opacity)
                                        .multilineTextAlignment(.leading)
                                    fullVideoBadge
                                }
                                Spacer(minLength: 0)
                                // Same trailing column as the Up Next and Comments chevrons,
                                // centred on the title's first line.
                                DisclosureChevron(isExpanded: isDetailsExpanded)
                                    .foregroundStyle(.secondary)
                                    .frame(width: MediaStyle.actionSize, height: titleLineHeight)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(ResponsiveButtonStyle())
                        .accessibilityLabel(accessibilityTitle(branding.title(for: video)))
                        .accessibilityValue(isDetailsExpanded ? "Expanded" : "Collapsed")
                        .accessibilityHint("Shows or hides video details")
                    } else {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            title(branding.title(for: video))
                                .contentTransition(.opacity)
                                .multilineTextAlignment(.leading)
                            fullVideoBadge
                            Spacer(minLength: 0)
                        }
                    }
                    if branding.hasTitleReplacement(for: video) {
                        DeArrowToggleButton(video: video, model: branding)
                    }
                }

                if video.isLive || !statsText.isEmpty {
                    HStack(spacing: 7) {
                        if video.isLive {
                            Text("LIVE")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(.red, in: RoundedRectangle(cornerRadius: 3))
                        }
                        if !statsText.isEmpty {
                            Text(statsText)
                                .appFont(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        channelControl
                        Spacer(minLength: 4)
                        actions
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        channelControl
                        actions
                    }
                }
            }
            .padding(.horizontal)
            .alert(
                fullVideoLabel?.fullVideoLabelName ?? String(localized: "Full video label"),
                isPresented: $showingFullVideoDescription
            ) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(fullVideoLabel?.officialDescription ?? "")
            }
        }
    }

    /// Offline is concatenated into the title Text so it follows the last glyph, not a mid-line HStack slot.
    private func title(_ value: String) -> Text {
        let titleText = Text(value)
            .font(fontPreset.font(.title3, weight: .semibold))
        guard isPlayingOffline else { return titleText }
        return titleText
            + Text(verbatim: " ")
            + Text("Offline")
                .font(fontPreset.font(.caption2, weight: .medium))
                .foregroundStyle(.secondary)
    }

    @ViewBuilder
    private var fullVideoBadge: some View {
        if let fullVideoLabel, let name = fullVideoLabel.fullVideoLabelName {
            Button {
                showingFullVideoDescription = true
            } label: {
                HStack(spacing: 4) {
                    Circle()
                        .fill(fullVideoLabelColor(fullVideoLabel))
                        .frame(width: 6, height: 6)
                    Text(name)
                        .appFont(.caption2, weight: .medium)
                        .foregroundStyle(.secondary)
                }
                .fixedSize(horizontal: true, vertical: false)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Full video label: \(name)")
            .accessibilityHint("Shows the SponsorBlock description")
        }
    }

    private func fullVideoLabelColor(_ category: SponsorBlockCategory) -> Color {
        SponsorBlockColorPalette(json: sponsorBlockColorOverridesJSON).color(for: category)
    }

    private func accessibilityTitle(_ title: String) -> String {
        var parts = [title]
        if isPlayingOffline {
            parts.append(String(localized: "Playing offline"))
        }
        if let name = fullVideoLabel?.fullVideoLabelName {
            parts.append("\(String(localized: "Full video label")): \(name)")
        }
        return parts.joined(separator: ", ")
    }

    @ViewBuilder
    private var channelControl: some View {
        HStack(alignment: .center, spacing: 12) {
            if canOpenChannel {
                Button(action: onOpenChannel) { channelAvatar }
                    .buttonStyle(ResponsiveButtonStyle())
                    .accessibilityHidden(true)
            } else {
                channelAvatar
                    .accessibilityHidden(true)
            }

            VStack(alignment: .leading, spacing: 2) {
                if canOpenChannel {
                    Button(action: onOpenChannel) {
                        Text(video.channelName)
                            .appFont(.subheadline, weight: .medium)
                            .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
                            .multilineTextAlignment(.leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(ResponsiveButtonStyle())
                    .accessibilityLabel("Open channel, \(video.channelName)")
                } else {
                    Text(video.channelName)
                        .appFont(.subheadline, weight: .medium)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
                }
                if canSubscribe {
                    subscribeButton
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(minHeight: 44)
    }

    private var channelAvatar: some View {
        KFImage(video.channelThumbnailURL)
            .thumbnail(size: CGSize(width: Self.avatarSize, height: Self.avatarSize)) {
                Circle().fill(MediaStyle.placeholderFill)
            }
            .resizable()
            .scaledToFill()
            .frame(width: Self.avatarSize, height: Self.avatarSize)
            .clipShape(Circle())
    }

    private var canSubscribe: Bool {
        let channelID = video.channelID.trimmingCharacters(in: .whitespacesAndNewlines)
        return !channelID.isEmpty && !channelID.hasPrefix("fetch-")
    }

    private var subscribeButton: some View {
        let isSubscribed = subscriptions.contains(video.channelID)
        return Button {
            setSubscribed(!isSubscribed)
        } label: {
            Text(isSubscribed ? "Subscribed" : "Subscribe")
                .appFont(.caption, weight: .semibold)
                .foregroundStyle(isSubscribed ? AnyShapeStyle(.secondary) : AnyShapeStyle(.tint))
                .padding(.vertical, 4)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .animation(reduceMotion ? nil : InterfaceMotion.quick, value: isSubscribed)
        .accessibilityLabel(isSubscribed
            ? "Unsubscribe from \(video.channelName)"
            : "Subscribe to \(video.channelName)")
    }

    private func setSubscribed(_ subscribed: Bool) {
        guard subscribed else {
            subscriptions.remove(channelID: video.channelID)
            return
        }
        subscriptions.add(
            Channel(
                id: video.channelID,
                name: video.channelName,
                handle: nil,
                thumbnailURL: video.channelThumbnailURL,
                bannerURL: nil,
                subscriberCount: nil,
                videoCount: nil,
                isSubscribed: true,
                descriptionText: nil
            )
        )
    }
}
