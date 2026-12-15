import CoreGraphics

struct ChannelAvatarTransition {
    let sourceFrame: CGRect
    let viewerFrame: CGRect

    static let dismissDistance: CGFloat = 280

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

    static func dismissProgress(for translation: CGSize) -> CGFloat {
        min(1, hypot(translation.width, translation.height) / dismissDistance)
    }

    struct DismissalDrag {
        static let minimumPhotoScale: CGFloat = 0.3
        static let maximumTravel: CGFloat = 90

        let progress: CGFloat
        let translation: CGSize

        init(translation: CGSize) {
            let distance = hypot(translation.width, translation.height)
            progress = min(1, distance / ChannelAvatarTransition.dismissDistance)
            let resistance = 1 - progress * 0.6
            let travel = min(Self.maximumTravel, distance * resistance)
            let ratio = distance > 0 ? travel / distance : 0
            self.translation = CGSize(
                width: translation.width * ratio,
                height: translation.height * ratio
            )
        }

        var photoScale: CGFloat {
            1 - (1 - Self.minimumPhotoScale) * progress
        }
    }

    static func shouldDismiss(distance: CGFloat, projected: CGFloat) -> Bool {
        distance > dismissDistance * 0.4 || projected > dismissDistance * 0.75
    }
}
