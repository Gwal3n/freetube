import SwiftUI

@available(iOS 17.0, *)
struct PlaylistIdentityBlock: View {
    let details: PlaylistDetails

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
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

    private func abbreviated(_ value: Int) -> String {
        if value >= 1_000_000_000 { return String(format: "%.1fB", Double(value) / 1_000_000_000) }
        if value >= 1_000_000 { return String(format: "%.1fM", Double(value) / 1_000_000) }
        if value >= 1_000 { return String(format: "%.1fK", Double(value) / 1_000) }
        return "\(value)"
    }
}