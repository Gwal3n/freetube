import XCTest
@testable import FreeTube

@available(iOS 17.0, *)
final class SearchHistoryEntryTests: XCTestCase {
    func testKeyFoldsCaseDiacriticsAndWhitespace() {
        XCTAssertEqual(SearchHistoryEntry.key(for: "Taylor Swift"), "taylor swift")
        XCTAssertEqual(SearchHistoryEntry.key(for: "  Taylor   Swift  "), "taylor swift")
        XCTAssertEqual(SearchHistoryEntry.key(for: "Line\nbreak"), "line break")
        XCTAssertEqual(SearchHistoryEntry.key(for: "Café"), SearchHistoryEntry.key(for: "cafe"))
    }

    func testStoredQueryKeepsTheCasingThatWasTyped() {
        let entry = SearchHistoryEntry(query: "Taylor Swift")
        XCTAssertEqual(entry.query, "Taylor Swift")
        XCTAssertEqual(entry.key, "taylor swift")
    }

    func testRecasingAStoredQueryKeepsItsKey() {
        let entry = SearchHistoryEntry(query: "swift")
        entry.query = "Swift"
        XCTAssertEqual(entry.key, SearchHistoryEntry.key(for: "SWIFT"))
    }
}
