import SwiftUI
import Kingfisher

/// Content-sized card for a channel met in the comments: who it is, how big, how old, what it
/// last published and a couple of lines of about — enough to place a name without opening the
/// channel page and losing the thread being read. The identity row is the only way out to the
/// channel itself.
@available(iOS 17.0, *)
struct ChannelPreviewSheet: View {
    let request: ChannelPreviewRequest

    @Environment(PlayerStateManager.self) private var player
    @Environment(\.dismiss) private var dismiss
    @State private var metadata = ChannelPreviewMetadataStore.shared
    /// Height of the card's content. The card is fitted to exactly this, so it is also the
    /// whole card and never has to account for the strip a sheet keeps for the home indicator.
    @State private var contentHeight: CGFloat = 0

    /// Opening height, and the floor for a channel with little to show. Starting here rather
    /// than at a typical full card means the sheet only ever grows once the rest arrives — a
    /// card that opens tall and then collapses reads as a glitch — and a sparse channel keeps a
    /// card with the identity block centred in it instead of a sliver.
    private static let minimumHeight: CGFloat = 120
    private static let avatarSize: CGFloat = 52

    private var seed: Channel { request.seedChannel }

    private var details: Channel { metadata.enriched(seed) }

    private var pageInfo: ChannelPreviewPageInfo { metadata.pageInfo(for: request.id) }

    private var cardHeight: CGFloat { max(contentHeight, Self.minimumHeight) }

    private var aboutText: String {
        details.descriptionText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    /// The latest upload only earns a row while it is still recent; an old title says nothing
    /// about a channel that a reader looking up a commenter would care about.
    private var latestTitle: String? {
        guard pageInfo.showsLatestTitle,
              let title = pageInfo.latestTitle?.trimmingCharacters(in: .whitespacesAndNewlines),
              !title.isEmpty else { return nil }
        return title
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            identityRow
            infoBlock
        }
        .padding(.horizontal, 20)
        // Clearance under the system drag indicator; the block is centred in the card below, so
        // this and the bottom inset stay close enough to look deliberate.
        .padding(.top, 18)
        .padding(.bottom, 20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        // Measured here, before the card is claimed below, so the detent follows the content
        // and not the space the content was given.
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.height
        } action: { height in
            // Round up: a fractional detent shaves the last line by a sliver.
            let fitted = height.rounded(.up)
            guard fitted > 1, abs(fitted - contentHeight) > 0.5 else { return }
            contentHeight = fitted
        }
        // The card is exactly as tall as the block above, so it has to own the bottom strip the
        // sheet otherwise reserves for the home indicator. Left to the system, that strip is
        // taken out of a card that already ends above the indicator, and the leftover shows up
        // as dead space under the last line with the text pinned to the grabber.
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
        .ignoresSafeArea(.container, edges: .bottom)
        .presentationDetents([.height(cardHeight)])
        .presentationDragIndicator(.visible)
        .task(id: request.id) {
            await metadata.preparePreview(for: seed)
        }
    }

    // MARK: - Identity

    private var identityRow: some View {
        Button(action: openChannel) {
            HStack(alignment: .center, spacing: 12) {
                avatar

                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: details.name)
                        .appFont(.headline, weight: .semibold)
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    if let handle = details.handle?.trimmingCharacters(in: .whitespacesAndNewlines),
                       !handle.isEmpty {
                        Text(verbatim: handle)
                            .appFont(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    factsLine
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Open \(details.name)'s channel")
        .accessibilityHint("Leaves the comments for the channel page")
    }

    private var avatar: some View {
        ZStack {
            Circle().fill(MediaStyle.placeholderFill)
            Text(details.name.prefix(1).uppercased())
                .font(.title3.weight(.semibold))
                .foregroundStyle(.secondary)
            KFImage(details.thumbnailURL)
                .thumbnail(size: CGSize(width: Self.avatarSize, height: Self.avatarSize)) {
                    Color.clear
                }
                .resizable()
                .scaledToFill()
                .frame(width: Self.avatarSize, height: Self.avatarSize)
        }
        .frame(width: Self.avatarSize, height: Self.avatarSize)
        .clipShape(Circle())
        .overlay(Circle().strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private var factsLine: some View {
        if factParts.isEmpty {
            if metadata.isLoading(request.id) {
                ProgressView()
                    .controlSize(.mini)
                    .accessibilityLabel("Loading channel details")
            }
        } else {
            // Usually one line; a long subscriber count at large type is allowed to wrap
            // rather than truncate the joined year off the end.
            Text(verbatim: factParts.joined(separator: " · "))
                .appFont(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var factParts: [String] {
        var parts: [String] = []
        if let subscribers = details.subscriberCount {
            parts.append(subscriberLabel(subscribers))
        }
        if let videos = details.videoCount {
            parts.append(videoLabel(videos))
        }
        if let joined = pageInfo.joinedYearLabel {
            parts.append(joined)
        }
        return parts
    }

    // MARK: - Info

    @ViewBuilder
    private var infoBlock: some View {
        if latestTitle != nil || !aboutText.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                if let latestTitle {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text("Latest")
                            .appFont(.caption, weight: .semibold)
                            .foregroundStyle(.secondary)
                        Text(verbatim: latestTitle)
                            .appFont(.caption)
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel(String(localized: "Latest upload: \(latestTitle)"))
                }
                if !aboutText.isEmpty {
                    Text(verbatim: aboutText)
                        .appFont(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: - Actions

    private func openChannel() {
        let channelID = request.id
        dismiss()
        player.channelPreviewRequest = nil
        AppLog(subsystem: "com.leshko.freetube", category: "Navigation")
            .info("Channel preview opening channel; collapsing player")
        player.requestPlayerCollapse {
            NotificationCenter.default.post(name: .freetubeOpenChannel, object: channelID)
        }
    }

    // MARK: - Labels

    private func subscriberLabel(_ count: Int) -> String {
        count == 1
            ? String(localized: "1 subscriber")
            : String(localized: "\(Video.compactNumber(count)) subscribers")
    }

    private func videoLabel(_ count: Int) -> String {
        count == 1
            ? String(localized: "1 video")
            : String(localized: "\(Video.compactNumber(count)) videos")
    }
}
