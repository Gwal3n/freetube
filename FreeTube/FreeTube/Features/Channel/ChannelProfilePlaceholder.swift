import SwiftUI

/// Reserves the final header and first rows while channel data loads.
@available(iOS 17.0, *)
struct ChannelProfilePlaceholder: View {
    let headerOffset: CGFloat

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var compactThumbnailSize: CGSize {
        MediaStyle.compactVideoThumbnailSize(for: dynamicTypeSize)
    }

    var body: some View {
        VStack(spacing: 0) {
            ChannelProfileBanner(
                channel: nil,
                headerOffset: headerOffset,
                height: ChannelProfileMetrics.bannerHeight
            )

            HStack(alignment: .top, spacing: ChannelProfileMetrics.headerRowSpacing) {
                Circle()
                    .fill(MediaStyle.placeholderFill)
                    .frame(
                        width: ChannelProfileMetrics.avatarSize,
                        height: ChannelProfileMetrics.avatarSize
                    )

                VStack(alignment: .leading, spacing: 3) {
                    HStack(alignment: .bottom, spacing: 8) {
                        RoundedRectangle(cornerRadius: 4)
                            .fill(MediaStyle.placeholderFill)
                            .frame(maxWidth: 160)
                            .frame(height: 18)
                            .padding(.vertical, 3.5)

                        Spacer(minLength: 8)

                        RoundedRectangle(cornerRadius: 3)
                            .fill(MediaStyle.placeholderFill)
                            .frame(width: 64, height: 12)
                            .padding(.bottom, 3.5)
                    }
                    .padding(.top, 4)
                    .padding(.bottom, 7)
                    RoundedRectangle(cornerRadius: 3)
                        .fill(MediaStyle.placeholderFill)
                        .frame(maxWidth: 110)
                        .frame(height: 12)
                        .padding(.vertical, 4)
                    RoundedRectangle(cornerRadius: 3)
                        .fill(MediaStyle.placeholderFill)
                        .frame(maxWidth: 135)
                        .frame(height: 11)
                        .padding(.vertical, 3.5)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, ChannelProfileMetrics.headerRowInset)
            .padding(.top, 16)
            .padding(.bottom, 18)

            HStack(spacing: 26) {
                ForEach([CGFloat(54), 48, 62, 47], id: \.self) { width in
                    VStack(spacing: 7) {
                        RoundedRectangle(cornerRadius: 3)
                            .fill(MediaStyle.placeholderFill)
                            .frame(width: width, height: 12)
                            .frame(height: 20)
                        Color.clear.frame(height: 2.5)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 20)
            .padding(.top, 12)
            .padding(.bottom, 10)

            Color.clear.frame(height: ChannelProfileMetrics.contentTopInset)

            HStack {
                Spacer()
                RoundedRectangle(cornerRadius: 3)
                    .fill(MediaStyle.placeholderFill)
                    .frame(width: 82, height: 13)
                    .frame(height: 20)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)

            LazyVStack(spacing: 10) {
                ForEach(0..<4, id: \.self) { _ in
                    HStack(alignment: .top, spacing: 0) {
                        HStack(alignment: .top, spacing: MediaStyle.spacing) {
                            RoundedRectangle(cornerRadius: MediaStyle.thumbnailRadius)
                                .fill(MediaStyle.placeholderFill)
                                .frame(
                                    width: compactThumbnailSize.width,
                                    height: compactThumbnailSize.height
                                )
                            VStack(alignment: .leading, spacing: 4) {
                                VStack(alignment: .leading, spacing: 0) {
                                    RoundedRectangle(cornerRadius: 3)
                                        .fill(MediaStyle.placeholderFill)
                                        .frame(maxWidth: 170)
                                        .frame(height: 12)
                                        .padding(.vertical, 4)
                                    RoundedRectangle(cornerRadius: 3)
                                        .fill(MediaStyle.placeholderFill)
                                        .frame(maxWidth: 140)
                                        .frame(height: 12)
                                        .padding(.vertical, 4)
                                }
                                RoundedRectangle(cornerRadius: 3)
                                    .fill(MediaStyle.placeholderFill)
                                    .frame(maxWidth: 112)
                                    .frame(height: 10)
                                    .padding(.vertical, 3)
                                RoundedRectangle(cornerRadius: 3)
                                    .fill(MediaStyle.placeholderFill)
                                    .frame(width: 70, height: 9)
                                    .padding(.vertical, 2)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        Color.clear
                            .frame(width: MediaStyle.actionSize, height: MediaStyle.actionSize)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 3)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .modifier(SkeletonPulse())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Loading channel")
        .allowsHitTesting(false)
    }
}
