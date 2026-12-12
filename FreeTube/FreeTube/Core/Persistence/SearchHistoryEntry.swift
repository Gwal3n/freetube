import Foundation
import SwiftData

@available(iOS 17.0, *)
@Model
final class SearchHistoryEntry {
    /// The query as last typed, unique so one exact search is one row. The list matches it
    /// case-insensitively through `key`.
    @Attribute(.unique) var query: String
    var searchedAt: Date

    init(query: String, searchedAt: Date = .now) {
        self.query = query
        self.searchedAt = searchedAt
    }

    /// Case-, accent- and whitespace-folded form of `query`, for matching in memory. Computed, never
    /// stored: a mandatory unique column cannot be added to a store that already has rows.
    var key: String { Self.key(for: query) }

    static func key(for query: String) -> String {
        query
            .collapsingDisplayWhitespace
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }
}
