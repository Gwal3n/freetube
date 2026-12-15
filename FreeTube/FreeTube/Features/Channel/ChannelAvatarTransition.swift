import CoreGraphics

struct ChannelAvatarTransition {
    let sourceFrame: CGRect
    let viewerFrame: CGRect

    private static let dismissDistance: CGFloat = 260

    var photoDiameter: CGFloat {
        min(320, viewerFrame.width, viewerFrame.height)
    }

    var viewerCenter: CGPoint {
        CGPoint(x: viewerFrame.width / 2, y: viewerFrame.height / 2)
    }

    var sourceCenter: CGPoint {
        guard hasVisibleSource else { return viewerCenter }
        return CGPoint(x: sourceFrame.midX - viewerFrame.minX, y: sourceFrame.midY - viewerFrame.minY)
    }

    var sourceScale: CGFloat {
        guard hasVisibleSource, photoDiameter > 0 else { return 1 }
        return sourceFrame.width / photoDiameter
    }

    var hasVisibleSource: Bool {
        !sourceFrame.isEmpty && sourceFrame.intersects(viewerFrame)
    }

    struct DismissalDrag {
        static let minimumPhotoScale: CGFloat = 0.45

        let translation: CGSize
        private let progress: CGFloat

        init(translation: CGSize) {
            let distance = ChannelAvatarTransition.dragDistance(translation)
            progress = min(1, distance / ChannelAvatarTransition.dismissDistance)
            let resistance = 1 / (1 + distance / (2 * ChannelAvatarTransition.dismissDistance))
            self.translation = CGSize(width: translation.width * resistance, height: translation.height * resistance)
        }

        var backdropOpacity: Double { Double((1 - progress) * (1 - progress)) }
        var photoOpacity: Double { Double(1 - progress * progress * (3 - 2 * progress)) }
        var photoScale: CGFloat { 1 - (1 - Self.minimumPhotoScale) * progress }
    }

    static func shouldDismiss(after translation: CGSize, projected: CGSize) -> Bool {
        dragDistance(translation) > dismissDistance * 0.45 || dragDistance(projected) > dismissDistance * 0.75
    }

    private static func dragDistance(_ translation: CGSize) -> CGFloat {
        hypot(translation.width, translation.height)
    }
}
