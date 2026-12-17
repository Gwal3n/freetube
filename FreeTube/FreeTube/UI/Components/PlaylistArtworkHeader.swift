import SwiftUI
import UIKit

import Kingfisher

/// 16:9 playlist artwork behind the navigation and status areas, with the identity over the image.
@available(iOS 17.0, *)
struct PlaylistArtworkHeader: View {
    static let aspectRatio: CGFloat = 16 / 9

    let details: PlaylistDetails
    let imageData: Data?

    init(details: PlaylistDetails, imageData: Data? = nil) {
        self.details = details
        self.imageData = imageData
    }

    var body: some View {
        Color.clear
            .aspectRatio(Self.aspectRatio, contentMode: .fit)
            .overlay {
                GeometryReader { geometry in
                    let topExtension = max(0, geometry.frame(in: .global).minY)
                    let height = geometry.size.height + topExtension

                    artwork
                        .frame(width: geometry.size.width, height: height, alignment: .top)
                        .overlay(alignment: .bottomLeading) { identity }
                        .clipped()
                        .offset(y: -topExtension)
                }
            }
    }

    @ViewBuilder
    private var artwork: some View {
        if let imageData, let image = UIImage(data: imageData) {
            Image(uiImage: image)
                .resizable()
                .scaledToFill()
                .accessibilityHidden(true)
        } else {
            KFImage(thumbnailURL)
                .thumbnail(size: CGSize(width: 900, height: 506)) { placeholder }
                .resizable()
                .scaledToFill()
                .accessibilityHidden(true)
        }
    }

    private var thumbnailURL: URL? {
        details.playlist.thumbnailURL ?? details.videos.first?.thumbnailURL
    }

    private var placeholder: some View {
        MediaStyle.placeholderFill
            .overlay {
                Image(systemName: "play.rectangle")
                    .font(.title)
                    .foregroundStyle(.secondary)
            }
    }

    private var identity: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(details.playlist.title)
                .appFont(.title3, weight: .bold)
                .foregroundStyle(.white)
                .lineLimit(3)
                .shadow(color: .black.opacity(0.7), radius: 6, y: 2)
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
                .foregroundStyle(.white.opacity(0.85))
                .lineLimit(2)
                .shadow(color: .black.opacity(0.7), radius: 4, y: 1)
        }
        .padding(.horizontal)
        .padding(.bottom, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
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
