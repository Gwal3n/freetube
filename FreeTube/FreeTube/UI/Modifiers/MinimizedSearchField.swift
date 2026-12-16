import SwiftUI

extension View {
    /// Keeps the search field as a compact toolbar button over artwork on iOS 26.
    @ViewBuilder
    func minimizedSearchField() -> some View {
        if #available(iOS 26.0, *) {
            searchToolbarBehavior(.minimize)
        } else {
            self
        }
    }
}