import SwiftUI
import UIKit

@available(iOS 17.0, *)
@MainActor
final class CardPlatformPreviewController {
    weak var hostView: UIView?

    func setSourceHidden(_ hidden: Bool) {
        hostView?.alpha = hidden ? 0 : 1
    }
}
