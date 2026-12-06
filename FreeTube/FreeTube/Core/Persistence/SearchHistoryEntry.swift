import Foundation
import SwiftData

@available(iOS 17.0, *)
@Model
final class SearchHistoryEntry {
    /// Case-, accent- and whitespace-folded form of `query`. Unique, so one search is one row.
    @Attribute(.unique) var key: String
    /// The query as last typed, shown in the list and used to run the search.
    var query: String
    var searchedAt: Date

    init(query: String, searchedAt: Date = .now) {
        self.key = Self.key(for: query)
        self.query = query
        self.searchedAt = searchedAt
    }

    static func key(for query: String) -> String {
        query
            .collapsingDisplayWhitespace
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }
}
