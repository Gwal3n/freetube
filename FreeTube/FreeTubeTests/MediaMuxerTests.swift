import AVFoundation
import XCTest
@testable import FreeTube

/// The native muxer must refuse anything it cannot handle, so the caller falls back to ffmpeg.
@available(iOS 17.0, *)
final class MediaMuxerTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("MediaMuxerTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    func testCombineRefusesFilesThatAreNotMedia() async throws {
        let video = try write("not a video", named: "video.mp4")
        let audio = try write("not audio", named: "audio.m4a")
        let output = directory.appendingPathComponent("output.mp4")

        let combined = await MediaMuxer.combine(video: video, audio: audio, into: output)

        XCTAssertFalse(combined)
        XCTAssertFalse(FileManager.default.fileExists(atPath: output.path))
    }

    func testAudioOnlyRefusesAFileThatIsNotMedia() async throws {
        let audio = try write("not audio", named: "audio.m4a")
        let output = directory.appendingPathComponent("output.mp4")

        let converted = await MediaMuxer.audioOnly(audio, into: output)

        XCTAssertFalse(converted)
        XCTAssertFalse(FileManager.default.fileExists(atPath: output.path))
    }

    func testRemuxRefusesAFileThatIsNotMedia() async throws {
        let source = try write("not media", named: "source.mp4")
        let output = directory.appendingPathComponent("output.mp4")

        let remuxed = await MediaMuxer.remux(source, into: output)

        XCTAssertFalse(remuxed)
        XCTAssertFalse(FileManager.default.fileExists(atPath: output.path))
    }

    private func write(_ text: String, named name: String) throws -> URL {
        let url = directory.appendingPathComponent(name)
        try Data(text.utf8).write(to: url)
        return url
    }
}
