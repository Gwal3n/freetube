import SwiftUI

import Kingfisher

/// Full-screen channel photo. Pinch or double-tap to zoom, drag to pan, and tap outside to close.
@available(iOS 17.0, *)
struct ChannelAvatarViewer: View {
    let channel: Channel

    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var zoom: CGFloat = 1
    @State private var committedZoom: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var committedOffset: CGSize = .zero

    private static let maximumZoom: CGFloat = 4
    private static let photoSize: CGFloat = 320

    private var isZoomed: Bool { committedZoom > 1.01 }

    var body: some View {
        ZStack {
            Color.black
                .ignoresSafeArea()
                .onTapGesture { dismiss() }

            photo
                .scaleEffect(zoom)
                .offset(offset)
                .gesture(panGesture)
                .simultaneousGesture(magnifyGesture)
                .onTapGesture(count: 2) { toggleZoom() }
                .accessibilityLabel(channel.name)
                .accessibilityAddTraits(.isImage)
        }
        .overlay(alignment: .topTrailing) {
            closeButton
        }
        .statusBarHidden(true)
    }

    private var photo: some View {
        KFImage(channel.thumbnailURL)
            .thumbnail(size: CGSize(width: 800, height: 800)) {
                Circle()
                    .fill(Color(white: 0.2))
                    .overlay {
                        Text(channel.name.prefix(1).uppercased())
                            .font(.largeTitle.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.8))
                    }
            }
            .resizable()
            .scaledToFit()
            .frame(maxWidth: Self.photoSize, maxHeight: Self.photoSize)
            .clipShape(Circle())
    }

    private var closeButton: some View {
        Button {
            dismiss()
        } label: {
            Image(systemName: "xmark")
                .font(.body.weight(.semibold))
                .foregroundStyle(.white)
                .frame(width: MediaStyle.actionSize, height: MediaStyle.actionSize)
                .background(.black.opacity(0.45), in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .padding(12)
        .accessibilityLabel("Close")
    }

    private var magnifyGesture: some Gesture {
        MagnifyGesture(minimumScaleDelta: 0)
            .onChanged { value in
                zoom = min(Self.maximumZoom, max(1, committedZoom * value.magnification))
            }
            .onEnded { _ in
                committedZoom = zoom
                if !isZoomed { resetOffset() }
            }
    }

    private var panGesture: some Gesture {
        DragGesture(minimumDistance: 8)
            .onChanged { value in
                guard isZoomed else { return }
                offset = CGSize(
                    width: committedOffset.width + value.translation.width,
                    height: committedOffset.height + value.translation.height
                )
            }
            .onEnded { _ in
                guard isZoomed else { return }
                let limit = Self.photoSize * (committedZoom - 1) / 2
                offset = CGSize(
                    width: min(max(offset.width, -limit), limit),
                    height: min(max(offset.height, -limit), limit)
                )
                committedOffset = offset
            }
    }

    private func toggleZoom() {
        withAnimation(reduceMotion ? nil : InterfaceMotion.quick) {
            if isZoomed {
                zoom = 1
                committedZoom = 1
                resetOffset()
            } else {
                zoom = 2.5
                committedZoom = 2.5
            }
        }
    }

    private func resetOffset() {
        offset = .zero
        committedOffset = .zero
    }
}
