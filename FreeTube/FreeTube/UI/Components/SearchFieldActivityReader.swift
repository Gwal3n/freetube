import SwiftUI

/// Reads `isSearching` inside the searchable modifier's content, where SwiftUI provides it.
@available(iOS 17.0, *)
struct SearchFieldActivityReader: View {
    @Environment(\.isSearching) private var isSearching

    var body: some View {
        Color.clear
            .preference(key: SearchFieldActivityKey.self, value: isSearching)
    }
}
