import XCTest
@testable import FreeTube

final class DownloadOverallProgressTests: XCTestCase {
    func testBothTracksShareOneByteFraction() {
        var progress = DownloadOverallProgress()
        XCTAssertEqual(progress.update(0.5, phase: "video"), 0.49, accuracy: 0.001)
        XCTAssertEqual(progress.update(0.55, phase: "audio"), 0.539, accuracy: 0.001)
        XCTAssertEqual(progress.update(1, phase: "audio"), 0.98, accuracy: 0.001)
        XCTAssertEqual(progress.update(0, phase: "muxing"), 0.98, accuracy: 0.001)
        XCTAssertLessThan(progress.update(1, phase: "muxing"), 1)
    }

    func testWholeTransferAndRetriesNeverRegressOrPrematurelyFinish() {
        var progress = DownloadOverallProgress()
        XCTAssertEqual(progress.update(1, phase: "stream"), 0.98, accuracy: 0.001)
        XCTAssertEqual(progress.update(0, phase: "stream"), 0.98, accuracy: 0.001)
        XCTAssertLessThan(progress.value, 1)
    }

    func testInvalidSamplesAreSafe() {
        var progress = DownloadOverallProgress()
        XCTAssertEqual(progress.update(0, phase: "audio"), 0)
        XCTAssertEqual(progress.update(.nan, phase: "audio"), 0)
        XCTAssertEqual(progress.update(-1, phase: "audio"), 0)
        XCTAssertEqual(progress.update(2, phase: "audio"), 0.98, accuracy: 0.001)
    }
}
