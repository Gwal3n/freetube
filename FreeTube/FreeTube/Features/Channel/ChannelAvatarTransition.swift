import CoreGraphics
import Foundation

struct ChannelAvatarTransition {
    let sourceFrame: CGRect
    let viewerFrame: CGRect

    /// Finger travel of a deliberate swipe: the backdrop is fully clear when it is reached.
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

    /// Damped drag state for the photo and the backdrop behind it.
    struct DismissalDrag {
        /// Travel the photo follows exactly, before resistance begins.
        static let followDistance: CGFloat = 90
        /// Extra travel the barrier keeps yielding, gradually.
        static let barrierGive: CGFloat = 45
        static let barrierWidth: CGFloat = 120
        static let minimumPhotoScale: CGFloat = 0.3
        /// Reaches 65% scale at half a swipe and keeps easing toward the floor after that.
        static let shrinkWidth: CGFloat = 202

        let translation: CGSize
        let progress: CGFloat
        let photoScale: CGFloat

        init(translation: CGSize) {
            let distance = hypot(translation.width, translation.height)
            let travel = Self.travel(for: distance)
            let ratio = distance > 0 ? travel / distance : 0
            self.translation = CGSize(
                width: translation.width * ratio,
                height: translation.height * ratio
            )
            progress = min(1, distance / ChannelAvatarTransition.dismissDistance)
            photoScale = Self.minimumPhotoScale
                + (1 - Self.minimumPhotoScale) * exp(-distance / Self.shrinkWidth)
        }

        /// 1:1 to `followDistance`, then a rubber band that keeps giving a little more.
        private static func travel(for distance: CGFloat) -> CGFloat {
            guard distance > followDistance else { return distance }
            return followDistance + barrierGive * tanh((distance - followDistance) / barrierWidth)
        }
    }

    static func shouldDismiss(distance: CGFloat, projected: CGFloat) -> Bool {
        distance > dismissDistance * 0.4 || projected > dismissDistance * 0.75
    }
}