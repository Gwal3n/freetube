import SwiftUI
import UIKit

import Kingfisher

/// Full-bleed playlist artwork behind the navigation and status areas.
@available(iOS 17.0, *)
struct PlaylistArtworkHeader: View {
    /// Taller than the 16:9 source so the image fills more of the screen and crops only sideways.
    static let aspectRatio: CGFloat = 3 / 2

    let thumbnailURL: URL?
    let imageData: Data?

    init(thumbnailURL: URL?, imageData: Data? = nil) {
        self.thumbnailURL = thumbnailURL
        self.imageData = imageData
    }

    var body: some View {
        Color.clear
            .aspectRatio(Self.aspectRatio, contentMode: .fit)
            .overlay {
                GeometryReader { geometry in
                    let topExtension = max(0, geometry.frame(in: .global).minY)

                    artwork
                        .frame(
                            width: geometry.size.width,
                            height: geometry.size.height + topExtension,
                            alignment: .top
                        )
                        .clipped()
                        .offset(y: -topExtension)
                }
            }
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
                .thumbnail(size: CGSize(width: 900, height: 600)) { placeholder }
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
}