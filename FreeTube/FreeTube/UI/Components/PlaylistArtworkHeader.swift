import SwiftUI
import UIKit

import Kingfisher

/// Playlist artwork behind the navigation and status areas, fading into the page like the
/// channel banner.
@available(iOS 17.0, *)
struct PlaylistArtworkHeader: View {
    let thumbnailURL: URL?
    let imageData: Data?

    init(thumbnailURL: URL?, imageData: Data? = nil) {
        self.thumbnailURL = thumbnailURL
        self.imageData = imageData
    }

    var body: some View {
        GeometryReader { geometry in
            let topExtension = max(0, geometry.frame(in: .global).minY)
            let height = geometry.size.height + topExtension

            artwork
                .frame(width: geometry.size.width, height: height)
                .overlay { scrim }
                .clipped()
                .offset(y: -topExtension)
        }
        .frame(height: ChannelProfileMetrics.bannerHeight)
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private var artwork: some View {
        if let imageData, let image = UIImage(data: imageData) {
            Image(uiImage: image)
                .resizable()
                .scaledToFill()
        } else {
            KFImage(thumbnailURL)
                .thumbnail(size: CGSize(width: 900, height: 500)) { placeholder }
                .resizable()
                .scaledToFill()
        }
    }

    private var placeholder: some View {
        MediaStyle.placeholderFill
            .overlay {
                Image(systemName: "play.rectangle")
                    .font(.title)
                    .foregroundStyle(.secondary)
            }
    }

    private var scrim: some View {
        LinearGradient(
            stops: [
                .init(color: .black.opacity(0.55), location: 0),
                .init(color: .clear, location: 0.35),
                .init(color: .clear, location: 0.55),
                .init(color: MediaStyle.pageBackground.opacity(0.95), location: 1)
            ],
            startPoint: .top,
            endPoint: .bottom
        )
    }
}