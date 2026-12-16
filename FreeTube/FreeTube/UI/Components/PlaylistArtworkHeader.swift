import SwiftUI
import UIKit

import Kingfisher

/// Full-bleed playlist artwork that runs beneath the navigation and status areas and resolves
/// into the page background, matching the channel banner.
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
        .aspectRatio(1.62, contentMode: .fit)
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
                .thumbnail(size: CGSize(width: 900, height: 560)) { placeholder }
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
                .init(color: .black.opacity(0.5), location: 0),
                .init(color: .clear, location: 0.18),
                .init(color: .clear, location: 0.34),
                .init(color: MediaStyle.pageBackground.opacity(0.9), location: 0.6),
                .init(color: MediaStyle.pageBackground, location: 0.78)
            ],
            startPoint: .top,
            endPoint: .bottom
        )
    }
}