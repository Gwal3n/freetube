import SwiftUI

/// Presentation-only playlist identity and statistics. Loading and actions remain in the screen.
@available(iOS 17.0, *)
struct PlaylistMetadataBlock: View {
    let details: PlaylistDetails
    @Binding var isExpanded: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(details.playlist.title)
                .appFont(.title3, weight: .bold)
                .lineLimit(3)
                .background {
                    GeometryReader { geometry in
                        Color.clear.preference(
                            key: PlaylistTitlePositionKey.self,
                            value: geometry.frame(in: .named("playlistScroll")).maxY
                        )
                    }
                }

            Text(byline)
                .appFont(.footnote)
                .foregroundStyle(.secondary)
                .lineLimit(2)

            if let description = details.playlist.descriptionText, !description.isEmpty {
                Text(description)
                    .appFont(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(isExpanded ? nil : 2)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)

                if showsDescriptionToggle(description) {
                    Button {
                        withAnimation(reduceMotion ? nil : InterfaceMotion.content) {
                            isExpanded.toggle()
                        }
                    } label: {
                        Text(isExpanded ? "Less" : "More")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.primary)
                            .frame(minHeight: MediaStyle.actionSize)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(ResponsiveButtonStyle())
                    .padding(.top, -10)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal)
    }

    private var byline: String {
        [details.playlist.channelName, videoCountText, viewsText]
            .compactMap { $0 }
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
    }

    private var videoCountText: String? {
        if let total = details.playlist.videoCount {
            return String(localized: "\(total) videos")
        }
        let loaded = details.videos.count
        guard loaded > 0 else { return nil }
        return String(localized: "\(loaded) videos")
    }

    private var viewsText: String? {
        guard let views = details.playlist.viewCount, views > 0 else { return nil }
        return String(localized: "\(abbreviated(views)) views")
    }

    private func showsDescriptionToggle(_ description: String) -> Bool {
        isExpanded || description.count > 110
    }

    private func abbreviated(_ value: Int) -> String {
        if value >= 1_000_000_000 { return String(format: "%.1fB", Double(value) / 1_000_000_000) }
        if value >= 1_000_000 { return String(format: "%.1fM", Double(value) / 1_000_000) }
        if value >= 1_000 { return String(format: "%.1fK", Double(value) / 1_000) }
        return "\(value)"
    }
}