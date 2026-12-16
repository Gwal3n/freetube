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

    func testBackdropFadesInProportionToTheSwipe() {
        let rest = ChannelAvatarTransition.DismissalDrag(translation: .zero)
        let halfway = ChannelAvatarTransition.DismissalDrag(translation: CGSize(width: 0, height: 140))
        let full = ChannelAvatarTransition.DismissalDrag(translation: CGSize(width: 0, height: 280))
        let beyond = ChannelAvatarTransition.DismissalDrag(translation: CGSize(width: 0, height: 600))

        XCTAssertEqual(rest.progress, 0)
        XCTAssertEqual(halfway.progress, 0.5, accuracy: 0.001)
        XCTAssertEqual(full.progress, 1)
        XCTAssertEqual(beyond.progress, 1)
    }

    func testPhotoFollowsTheFingerThenResistsWithoutStopping() {
        let followed = ChannelAvatarTransition.DismissalDrag(translation: CGSize(width: 0, height: 60))
        let halfway = ChannelAvatarTransition.DismissalDrag(translation: CGSize(width: 0, height: 140))
        let mid = ChannelAvatarTransition.DismissalDrag(translation: CGSize(width: 0, height: 200))
        let far = ChannelAvatarTransition.DismissalDrag(translation: CGSize(width: 0, height: 400))
        let veryFar = ChannelAvatarTransition.DismissalDrag(translation: CGSize(width: 0, height: 600))

        XCTAssertEqual(followed.translation.height, 60, accuracy: 0.001)
        XCTAssertEqual(halfway.translation.height, 107.7, accuracy: 0.2)
        XCTAssertLessThan(halfway.translation.height, 140)
        XCTAssertGreaterThan(mid.translation.height, halfway.translation.height)
        XCTAssertGreaterThan(far.translation.height, mid.translation.height)
        XCTAssertGreaterThan(veryFar.translation.height, far.translation.height)
        XCTAssertGreaterThan(veryFar.translation.height - far.translation.height, 0.2)
        XCTAssertLessThan(veryFar.translation.height, 140)
    }

    func testPhotoKeepsShrinkingAllTheWayThroughTheSwipe() {
        let rest = ChannelAvatarTransition.DismissalDrag(translation: .zero)
        let halfway = ChannelAvatarTransition.DismissalDrag(translation: CGSize(width: 0, height: 140))
        let full = ChannelAvatarTransition.DismissalDrag(translation: CGSize(width: 0, height: 280))
        let far = ChannelAvatarTransition.DismissalDrag(translation: CGSize(width: 0, height: 400))
        let veryFar = ChannelAvatarTransition.DismissalDrag(translation: CGSize(width: 0, height: 900))

        XCTAssertEqual(rest.photoScale, 1, accuracy: 0.001)
        XCTAssertEqual(halfway.photoScale, 0.65, accuracy: 0.005)
        XCTAssertLessThan(full.photoScale, halfway.photoScale)
        XCTAssertGreaterThan(full.photoScale, 0.4)
        XCTAssertLessThan(far.photoScale, full.photoScale)
        XCTAssertLessThan(veryFar.photoScale, far.photoScale)
        XCTAssertGreaterThan(veryFar.photoScale, ChannelAvatarTransition.DismissalDrag.minimumPhotoScale)
    }

    func testShortDragsSpringBackButLongDragsAndFlicksDismiss() {
        XCTAssertFalse(ChannelAvatarTransition.shouldDismiss(distance: 30, projected: 30))
        XCTAssertTrue(ChannelAvatarTransition.shouldDismiss(distance: 140, projected: 140))
        XCTAssertTrue(ChannelAvatarTransition.shouldDismiss(distance: 30, projected: 230))
    }
}