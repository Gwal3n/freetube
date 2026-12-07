import XCTest
@testable import FreeTube

/// The stores must never let a blob they cannot decode destroy what was on disk.
final class StoredJSONTests: XCTestCase {
    private var defaults: UserDefaults!
    private var suiteName: String!

    override func setUp() {
        super.setUp()
        suiteName = "StoredJSONTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        super.tearDown()
    }

    func testUnreadableBlobIsKeptBeforeTheStoreCanOverwriteIt() {
        let key = "com.leshko.freetube.savedMoments.v1"
        let original = Data("not the shape this model expects".utf8)
        defaults.set(original, forKey: key)

        let loaded = StoredJSON.load([SavedMoment].self, key: key, defaults: defaults)

        XCTAssertNil(loaded)
        XCTAssertEqual(defaults.data(forKey: StoredJSON.quarantineKey(for: key)), original)
    }

    func testUnreadableTextBlobIsKept() {
        let key = "com.leshko.freetube.blockedRules.v1"
        defaults.set("{ \"channels\": 3 }", forKey: key)

        let loaded = StoredJSON.load([String].self, textKey: key, defaults: defaults)

        XCTAssertNil(loaded)
        XCTAssertEqual(defaults.string(forKey: StoredJSON.quarantineKey(for: key)), "{ \"channels\": 3 }")
    }

    func testRepeatedLoadsOfTheSameBlobKeepOneCopy() {
        let key = "com.leshko.freetube.savedMoments.v1"
        let original = Data("unreadable".utf8)
        defaults.set(original, forKey: key)

        _ = StoredJSON.load([SavedMoment].self, key: key, defaults: defaults)
        _ = StoredJSON.load([SavedMoment].self, key: key, defaults: defaults)

        let copies = defaults.dictionaryRepresentation().keys.filter { $0.hasPrefix(key + ".unreadable") }
        XCTAssertEqual(copies.count, 1)
        XCTAssertEqual(defaults.data(forKey: StoredJSON.quarantineKey(for: key)), original)
    }

    func testAnotherUnreadableBlobKeepsTheOlderCopy() {
        let key = "com.leshko.freetube.savedMoments.v1"
        let first = Data("first".utf8)
        let second = Data("second".utf8)
        defaults.set(first, forKey: key)
        _ = StoredJSON.load([SavedMoment].self, key: key, defaults: defaults)

        defaults.set(second, forKey: key)
        _ = StoredJSON.load([SavedMoment].self, key: key, defaults: defaults)

        XCTAssertEqual(defaults.data(forKey: StoredJSON.quarantineKey(for: key)), second)
        let older = defaults.dictionaryRepresentation().keys
            .first { $0.hasPrefix(key + ".unreadable-") }
        XCTAssertNotNil(older)
        XCTAssertEqual(older.flatMap { defaults.data(forKey: $0) }, first)
    }

    func testReadableBlobIsReturnedAndNotQuarantined() throws {
        let key = "com.leshko.freetube.savedMoments.v1"
        let moments = [SavedMoment(id: UUID(), video: Self.video, time: 42, label: nil, savedAt: .now)]
        defaults.set(try JSONEncoder().encode(moments), forKey: key)

        let loaded = StoredJSON.load([SavedMoment].self, key: key, defaults: defaults)

        XCTAssertEqual(loaded?.count, 1)
        XCTAssertNil(defaults.data(forKey: StoredJSON.quarantineKey(for: key)))
    }

    private static let video = Video(
        id: "video-id",
        title: "Title",
        channelID: "channel-id",
        channelName: "Channel",
        channelThumbnailURL: nil,
        thumbnailURL: nil,
        duration: 60,
        viewCount: nil,
        publishedAt: nil,
        descriptionSnippet: nil,
        isLive: false,
        isShort: false
    )
}
