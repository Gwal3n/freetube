import Foundation
import SwiftData

@available(iOS 17.0, *)
@Model
final class SearchHistoryEntry {
    /// The query as last typed, shown in the list and used to run the search.
    @Attribute(.unique) var query: String
    var searchedAt: Date

    init(query: String, searchedAt: Date = .now) {
        self.query = query
        self.searchedAt = searchedAt
    }

    var key: String { Self.key(for: query) }

    static func key(for query: String) -> String {
        query
            .collapsingDisplayWhitespace
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }
}
