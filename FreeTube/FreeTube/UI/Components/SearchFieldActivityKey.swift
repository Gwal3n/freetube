import SwiftUI

@available(iOS 17.0, *)
struct SearchFieldActivityKey: PreferenceKey {
    static var defaultValue = false

    static func reduce(value: inout Bool, nextValue: () -> Bool) {
        value = value || nextValue()
    }
}
