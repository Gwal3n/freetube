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

    func testOffscreenSourceFallsBackToACenteredFade() {
        let transition = ChannelAvatarTransition(
            sourceFrame: CGRect(x: 20, y: -100, width: 72, height: 72),
            viewerFrame: CGRect(x: 0, y: 0, width: 390, height: 740)
        )

        XCTAssertFalse(transition.hasVisibleSource)
        XCTAssertEqual(transition.sourceCenter, transition.viewerCenter)
        XCTAssertEqual(transition.sourceScale, 1)
    }

    func testSwipeShrinksAndFadesPhotoAsBackdropClears() {
        let rest = ChannelAvatarTransition.DismissalDrag(translation: .zero)
        let halfway = ChannelAvatarTransition.DismissalDrag(translation: CGSize(width: 50, height: -120))
        let almostGone = ChannelAvatarTransition.DismissalDrag(translation: CGSize(width: 0, height: -230))
        let long = ChannelAvatarTransition.DismissalDrag(translation: CGSize(width: 0, height: -300))

        XCTAssertEqual(rest.backdropOpacity, 1)
        XCTAssertEqual(rest.photoOpacity, 1)
        XCTAssertEqual(rest.photoScale, 1)
        XCTAssertEqual(halfway.backdropOpacity, 0.25, accuracy: 0.001)
        XCTAssertEqual(halfway.photoOpacity, 0.5, accuracy: 0.001)
        XCTAssertLessThan(halfway.photoScale, 0.75)
        XCTAssertLessThan(hypot(halfway.translation.width, halfway.translation.height), 130)
        XCTAssertLessThan(almostGone.photoOpacity, 0.05)
        XCTAssertEqual(long.backdropOpacity, 0)
        XCTAssertEqual(long.photoOpacity, 0)
    }

    func testShortDragsSpringBackButLongDragsAndFlicksDismiss() {
        let short = CGSize(width: 0, height: 30)
        let long = CGSize(width: 0, height: 140)
        let flick = CGSize(width: 0, height: 210)

        XCTAssertFalse(ChannelAvatarTransition.shouldDismiss(after: short, projected: short))
        XCTAssertTrue(ChannelAvatarTransition.shouldDismiss(after: long, projected: long))
        XCTAssertTrue(ChannelAvatarTransition.shouldDismiss(after: short, projected: flick))
    }
}
