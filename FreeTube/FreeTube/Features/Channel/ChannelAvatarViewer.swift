import SwiftUI
import UIKit

import Kingfisher

@available(iOS 17.0, *)
struct ChannelAvatarViewer: View {
    let channelName: String
    let photoURL: URL?
    let thumbnail: UIImage?
    let sourceFrame: CGRect
    @Binding var sourceHidden: Bool
    let onClose: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isExpanded = false
    @State private var isClosing = false
    @State private var swipeExitOffset: CGSize?
    @State private var zoom: CGFloat = 1
    @State private var pan: CGSize = .zero
    @GestureState(resetTransaction: Transaction(animation: .spring(duration: 0.3, bounce: 0.12)))
    private var interaction = Interaction()

    private struct Interaction {
        var magnification: CGFloat?
        var translation: CGSize = .zero
    }

    private var isZoomed: Bool { zoom > 1 }
    private var dismissalDrag: ChannelAvatarTransition.DismissalDrag {
        let translation = isZoomed || interaction.magnification != nil ? .zero : interaction.translation
        return ChannelAvatarTransition.DismissalDrag(translation: translation)
    }

    private var backdropOpacity: Double { isExpanded ? dismissalDrag.backdropOpacity : 0 }

    private func photoOpacity(_ transition: ChannelAvatarTransition) -> Double {
        if swipeExitOffset != nil { return 0 }
        if isExpanded { return dismissalDrag.photoOpacity }
        return !reduceMotion && transition.hasVisibleSource ? 1 : 0
    }

    var body: some View {
        GeometryReader { proxy in
            let transition = ChannelAvatarTransition(sourceFrame: sourceFrame, viewerFrame: proxy.frame(in: .global))
            ZStack {
                Color.black.opacity(backdropOpacity)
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
            .gesture(photoGesture(diameter: transition.photoDiameter))
            .overlay(alignment: .topTrailing) {
                closeButton
                    .opacity(backdropOpacity)
                    .allowsHitTesting(isExpanded)
            }
            .allowsHitTesting(isExpanded && !isClosing)
            .onGeometryChange(for: CGSize.self) { $0.size } action: { size in
                guard size.width > 0, size.height > 0, !isExpanded, !isClosing else { return }
                withAnimation(reduceMotion ? .easeOut(duration: 0.2) : .smooth(duration: 0.36)) {
                    isExpanded = true
                } completion: {
                    if !isClosing { sourceHidden = false }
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
        if swipeExitOffset != nil {
            return reduceMotion ? 1 : ChannelAvatarTransition.DismissalDrag.minimumPhotoScale
        }
        guard isExpanded else { return reduceMotion ? 1 : transition.sourceScale }
        let shrink = reduceMotion ? 1 : dismissalDrag.photoScale
        return clampedZoom(zoom * (interaction.magnification ?? 1)) * shrink
    }

    private func photoCenter(_ transition: ChannelAvatarTransition) -> CGPoint {
        if let swipeExitOffset {
            return center(transition.viewerCenter, translatedBy: swipeExitOffset)
        }
        guard isExpanded else { return reduceMotion ? transition.viewerCenter : transition.sourceCenter }
        if !isZoomed && interaction.magnification == nil {
            return center(transition.viewerCenter, translatedBy: dismissalDrag.translation)
        }
        return CGPoint(
            x: transition.viewerCenter.x + pan.width + interaction.translation.width,
            y: transition.viewerCenter.y + pan.height + interaction.translation.height
        )
    }

    private func center(_ center: CGPoint, translatedBy translation: CGSize) -> CGPoint {
        CGPoint(x: center.x + translation.width, y: center.y + translation.height)
    }

    private func photoGesture(diameter: CGFloat) -> some Gesture {
        MagnifyGesture(minimumScaleDelta: 0)
            .simultaneously(with: DragGesture(minimumDistance: 8))
            .updating($interaction) { value, state, transaction in
                transaction.animation = nil
                state.magnification = value.first?.magnification
                state.translation = value.second?.translation ?? .zero
            }
            .onEnded { value in
                let translation = value.second?.translation ?? .zero
                if let magnification = value.first?.magnification {
                    settleZoom(clampedZoom(zoom * magnification), translation: translation, diameter: diameter)
                } else if isZoomed {
                    settleZoom(zoom, translation: translation, diameter: diameter)
                } else if let drag = value.second,
                          ChannelAvatarTransition.shouldDismiss(after: translation, projected: drag.predictedEndTranslation) {
                    let offset = ChannelAvatarTransition.DismissalDrag(translation: translation).translation
                    close(afterSwipe: CGSize(width: offset.width * 1.12, height: offset.height * 1.12))
                }
            }
    }

    private func settleZoom(_ scale: CGFloat, translation: CGSize, diameter: CGFloat) {
        let limit = diameter * (scale - 1) / 2
        withAnimation(reduceMotion ? nil : .smooth(duration: 0.22)) {
            zoom = scale
            pan = CGSize(
                width: min(max(pan.width + translation.width, -limit), limit),
                height: min(max(pan.height + translation.height, -limit), limit)
            )
        }
    }

    private func clampedZoom(_ scale: CGFloat) -> CGFloat {
        min(4, max(1, scale))
    }

    private func toggleZoom() {
        withAnimation(reduceMotion ? nil : InterfaceMotion.quick) {
            zoom = isZoomed ? 1 : 2.5
            pan = .zero
        }
    }

    private func close(afterSwipe offset: CGSize? = nil) {
        guard !isClosing else { return }
        isClosing = true
        sourceHidden = offset == nil && !reduceMotion

        let animation: Animation = if offset != nil || reduceMotion {
            .easeOut(duration: 0.18)
        } else {
            .smooth(duration: 0.28)
        }
        withAnimation(animation, completionCriteria: .removed) {
            swipeExitOffset = offset
            isExpanded = false
        } completion: {
            onClose()
        }
    }
}
