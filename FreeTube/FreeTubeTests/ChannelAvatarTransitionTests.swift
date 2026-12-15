import CoreGraphics
import XCTest
@testable import FreeTube

final class ChannelAvatarTransitionTests: XCTestCase {
    func testOpeningUsesTheTappedAvatarFrameInViewerCoordinates() {
        let transition = ChannelAvatarTransition(
            sourceFrame: CGRect(x: 40, y: 180, width: 72, height: 72),
            viewerFrame: CGRect(x: 20, y: 50, width: 390, height: 760)
        )

        XCTAssertEqual(transition.sourceCenter, CGPoint(x: 56, y: 166))
        XCTAssertEqual(transition.photoDiameter * transition.sourceScale, 72, accuracy: 0.001)
        XCTAssertEqual(transition.viewerCenter, CGPoint(x: 195, y: 380))
    }

    func testOffscreenSourceFallsBackToACenteredPhoto() {
        let transition = ChannelAvatarTransition(
            sourceFrame: CGRect(x: 20, y: -100, width: 72, height: 72),
            viewerFrame: CGRect(x: 0, y: 0, width: 390, height: 740)
        )

        XCTAssertFalse(transition.hasVisibleSource)
        XCTAssertEqual(transition.sourceCenter, transition.viewerCenter)
        XCTAssertEqual(transition.sourceScale, 1)
    }

    func testDismissProgressFollowsDragDistanceAndStopsAtOne() {
        let rest = ChannelAvatarTransition.dismissProgress(for: .zero)
        let halfway = ChannelAvatarTransition.dismissProgress(for: CGSize(width: 0, height: 140))
        let long = ChannelAvatarTransition.dismissProgress(for: CGSize(width: 0, height: 400))

        XCTAssertEqual(rest, 0)
        XCTAssertEqual(halfway, 0.5, accuracy: 0.001)
        XCTAssertEqual(long, 1)
    }

    func testDragSoftlyResistsNearTheLimit() {
        let rest = ChannelAvatarTransition.DismissalDrag(translation: .zero)
        let halfway = ChannelAvatarTransition.DismissalDrag(translation: CGSize(width: 0, height: 140))
        let far = ChannelAvatarTransition.DismissalDrag(translation: CGSize(width: 0, height: 400))
        let veryFar = ChannelAvatarTransition.DismissalDrag(translation: CGSize(width: 0, height: 800))

        XCTAssertEqual(rest.translation.width, 0)
        XCTAssertEqual(rest.photoScale, 1)
        XCTAssertEqual(halfway.progress, 0.5, accuracy: 0.001)
        XCTAssertGreaterThan(halfway.translation.height, 90)
        XCTAssertLessThan(halfway.translation.height, ChannelAvatarTransition.DismissalDrag.softLimit)
        XCTAssertGreaterThan(far.translation.height, halfway.translation.height)
        XCTAssertLessThan(far.translation.height, ChannelAvatarTransition.DismissalDrag.softLimit)
        XCTAssertGreaterThan(veryFar.translation.height, 99)
        XCTAssertLessThanOrEqual(veryFar.translation.height, ChannelAvatarTransition.DismissalDrag.softLimit)
        XCTAssertEqual(halfway.photoScale, 0.65, accuracy: 0.001)
        XCTAssertEqual(veryFar.photoScale, 0.3, accuracy: 0.001)
    }

    func testShortDragsSpringBackButLongDragsAndFlicksDismiss() {
        XCTAssertFalse(ChannelAvatarTransition.shouldDismiss(distance: 30, projected: 30))
        XCTAssertTrue(ChannelAvatarTransition.shouldDismiss(distance: 140, projected: 140))
        XCTAssertTrue(ChannelAvatarTransition.shouldDismiss(distance: 30, projected: 230))
    }
}
