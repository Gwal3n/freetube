import SwiftUI

import Kingfisher

@available(iOS 17.0, *)
struct ChannelAvatarViewer: View {
    let channelName: String
    let photoURL: URL?
    let thumbnail: UIImage?
    let sourceFrame: CGRect
    let onClose: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isExpanded = false
    @State private var isClosing = false
    @State private var dragOffset: CGSize = .zero
    @State private var zoom: CGFloat = 1
    @State private var committedZoom: CGFloat = 1
    @State private var pan: CGSize = .zero
    @State private var committedPan: CGSize = .zero

    private static let maximumZoom: CGFloat = 4

    private var isZoomed: Bool { committedZoom > 1.01 }

    var body: some View {
        GeometryReader { proxy in
            let transition = ChannelAvatarTransition(
                sourceFrame: sourceFrame,
                viewerFrame: proxy.frame(in: .global)
            )
            let drag = ChannelAvatarTransition.DismissalDrag(
                translation: isZoomed ? .zero : dragOffset
            )
            let backdropOpacity = isExpanded ? 1 - drag.progress : 0

            ZStack {
                Color.black
                    .opacity(backdropOpacity)
                    .ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture { close() }
                    .accessibilityHidden(true)

                photo(diameter: transition.photoDiameter)
                    .scaleEffect(photoScale(transition))
                    .position(photoCenter(transition))
                    .opacity(photoOpacity(transition))
                    .accessibilityLabel(channelName)
                    .accessibilityAddTraits(.isImage)
            }
            .contentShape(Rectangle())
            .gesture(
                photoGesture(diameter: transition.photoDiameter),
                including: isExpanded && !isClosing ? .all : .subviews
            )
            .overlay(alignment: .topTrailing) {
                closeButton
                    .opacity(backdropOpacity)
                    .allowsHitTesting(isExpanded && !isClosing)
            }
            .allowsHitTesting(!isClosing)
            .onGeometryChange(for: CGSize.self) { $0.size } action: { size in
                guard size.width > 0, size.height > 0, !isExpanded, !isClosing else { return }
                withAnimation(reduceMotion ? .easeOut(duration: 0.2) : .smooth(duration: 0.36)) {
                    isExpanded = true
                }
            }
        }
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape) { close() }
        .statusBarHidden(true)
    }

    private func photo(diameter: CGFloat) -> some View {
        ZStack {
            Color(white: 0.2)
            if let thumbnail {
                Image(uiImage: thumbnail)
                    .resizable()
                    .scaledToFill()
            } else {
                Text(channelName.prefix(1).uppercased())
                    .font(.largeTitle.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.8))
            }
            KFImage(photoURL)
                .thumbnail(size: CGSize(width: 800, height: 800)) { Color.clear }
                .resizable()
                .scaledToFill()
        }
        .frame(width: diameter, height: diameter)
        .clipShape(Circle())
        .contentShape(Circle())
        .onTapGesture(count: 2, perform: toggleZoom)
    }

    private var closeButton: some View {
        Button { close() } label: {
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

    private func photoScale(_ transition: ChannelAvatarTransition) -> CGFloat {
        guard isExpanded else {
            return reduceMotion || !transition.hasVisibleSource ? 1 : transition.sourceScale
        }
        let drag = ChannelAvatarTransition.DismissalDrag(
            translation: isZoomed ? .zero : dragOffset
        )
        return zoom * drag.photoScale
    }

    private func photoCenter(_ transition: ChannelAvatarTransition) -> CGPoint {
        guard isExpanded else {
            return reduceMotion || !transition.hasVisibleSource ? transition.viewerCenter : transition.sourceCenter
        }
        if isZoomed { return center(transition.viewerCenter, translatedBy: pan) }
        let drag = ChannelAvatarTransition.DismissalDrag(translation: dragOffset)
        return center(transition.viewerCenter, translatedBy: drag.translation)
    }

    private func photoOpacity(_ transition: ChannelAvatarTransition) -> Double {
        if isExpanded { return 1 }
        return reduceMotion || !transition.hasVisibleSource ? 0 : 1
    }

    private func center(_ center: CGPoint, translatedBy translation: CGSize) -> CGPoint {
        CGPoint(x: center.x + translation.width, y: center.y + translation.height)
    }

    private func photoGesture(diameter: CGFloat) -> some Gesture {
        MagnifyGesture(minimumScaleDelta: 0)
            .simultaneously(with: DragGesture(minimumDistance: 8))
            .onChanged { value in
                guard isExpanded, !isClosing else { return }
                if let magnification = value.first?.magnification {
                    zoom = min(Self.maximumZoom, max(1, committedZoom * magnification))
                    return
                }
                guard let drag = value.second else { return }
                if isZoomed {
                    pan = CGSize(
                        width: committedPan.width + drag.translation.width,
                        height: committedPan.height + drag.translation.height
                    )
                } else {
                    dragOffset = drag.translation
                }
            }
            .onEnded { value in
                guard isExpanded, !isClosing else { return }
                if let magnification = value.first?.magnification {
                    committedZoom = min(Self.maximumZoom, max(1, committedZoom * magnification))
                    zoom = committedZoom
                    if zoom <= 1.01 {
                        committedZoom = 1
                        committedPan = .zero
                        withAnimation(reduceMotion ? nil : .spring(duration: 0.3, bounce: 0.12)) {
                            pan = .zero
                        }
                    } else {
                        clampPan(diameter: diameter)
                        committedPan = pan
                    }
                    return
                }
                guard let drag = value.second else { return }
                if isZoomed {
                    clampPan(diameter: diameter)
                    committedPan = pan
                    return
                }
                let distance = hypot(drag.translation.width, drag.translation.height)
                let projected = hypot(drag.predictedEndTranslation.width, drag.predictedEndTranslation.height)
                if ChannelAvatarTransition.shouldDismiss(distance: distance, projected: projected) {
                    close()
                } else {
                    withAnimation(reduceMotion ? nil : .spring(duration: 0.3, bounce: 0.12)) {
                        dragOffset = .zero
                    }
                }
            }
    }

    private func clampPan(diameter: CGFloat) {
        let limit = diameter * (committedZoom - 1) / 2
        pan = CGSize(
            width: min(max(pan.width, -limit), limit),
            height: min(max(pan.height, -limit), limit)
        )
    }

    private func toggleZoom() {
        withAnimation(reduceMotion ? nil : InterfaceMotion.quick) {
            zoom = isZoomed ? 1 : 2.5
            committedZoom = zoom
            pan = .zero
            committedPan = .zero
        }
    }

    private func close() {
        guard !isClosing else { return }
        isClosing = true
        withAnimation(reduceMotion ? .easeOut(duration: 0.2) : .smooth(duration: 0.3)) {
            isExpanded = false
            dragOffset = .zero
        } completion: {
            onClose()
        }
    }
}
