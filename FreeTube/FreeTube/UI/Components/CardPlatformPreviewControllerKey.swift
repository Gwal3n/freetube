import SwiftUI

@available(iOS 17.0, *)
private struct CardPlatformPreviewControllerKey: EnvironmentKey {
    static let defaultValue: CardPlatformPreviewController? = nil
}

@available(iOS 17.0, *)
extension EnvironmentValues {
    var cardPlatformPreviewController: CardPlatformPreviewController? {
        get { self[CardPlatformPreviewControllerKey.self] }
        set { self[CardPlatformPreviewControllerKey.self] = newValue }
    }
}
