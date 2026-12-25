import SwiftData
import SwiftUI
import UIKit

/// Hosts one carousel card in its own view. Cards that share a scroll container's platform view
/// also share its context-menu interaction, which lifts the whole shelf and previews its first card.
@available(iOS 17.0, *)
struct CardPlatformHost<Content: View>: UIViewRepresentable {
    @Environment(PlayerStateManager.self) private var player
    @Environment(AppErrorPresenter.self) private var errorPresenter
    @Environment(\.modelContext) private var modelContext
    @Environment(\.appFontPreset) private var appFontPreset
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.displayScale) private var displayScale
    @Environment(\.layoutDirection) private var layoutDirection

    let width: CGFloat
    let content: Content

    @MainActor
    final class Coordinator {
        var host: UIHostingController<AnyView>?
        weak var parent: UIViewController?
        let previewController = CardPlatformPreviewController()
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> UIView {
        let coordinator = context.coordinator
        let host = UIHostingController(rootView: configuredContent(previewController: coordinator.previewController))
        host.view.backgroundColor = .clear
        host.safeAreaRegions = []
        host.view.translatesAutoresizingMaskIntoConstraints = false

        let container = CardHostContainer()
        container.backgroundColor = .clear
        container.addSubview(host.view)
        NSLayoutConstraint.activate([
            host.view.topAnchor.constraint(equalTo: container.topAnchor),
            host.view.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            host.view.bottomAnchor.constraint(equalTo: container.bottomAnchor)
        ])
        coordinator.host = host
        coordinator.previewController.hostView = container
        container.onMoveToWindow = { [weak container] in
            Self.attach(host: host, from: container, coordinator: coordinator)
        }
        return container
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        context.coordinator.host?.rootView = configuredContent(
            previewController: context.coordinator.previewController
        )
    }

    static func dismantleUIView(_ uiView: UIView, coordinator: Coordinator) {
        guard let host = coordinator.host else { return }
        host.willMove(toParent: nil)
        host.view.removeFromSuperview()
        host.removeFromParent()
        coordinator.host = nil
        coordinator.parent = nil
        coordinator.previewController.hostView = nil
    }

    func sizeThatFits(
        _ proposal: ProposedViewSize,
        uiView: UIView,
        context: Context
    ) -> CGSize? {
        guard let host = context.coordinator.host, width > 0 else { return nil }
        let measured = host.sizeThatFits(
            in: CGSize(width: width, height: .greatestFiniteMagnitude)
        )
        guard measured.height.isFinite else { return nil }
        let scale = max(1, displayScale)
        return CGSize(width: width, height: max(1, (measured.height * scale).rounded(.up) / scale))
    }

    private func configuredContent(
        previewController: CardPlatformPreviewController
    ) -> AnyView {
        AnyView(
            content
                .environment(player)
                .environment(errorPresenter)
                .environment(\.modelContext, modelContext)
                .environment(\.appFontPreset, appFontPreset)
                .environment(\.dynamicTypeSize, dynamicTypeSize)
                .environment(\.colorScheme, colorScheme)
                .environment(\.layoutDirection, layoutDirection)
                .environment(\.cardPlatformPreviewController, previewController)
        )
    }

    private static func attach(
        host: UIHostingController<AnyView>,
        from view: UIView?,
        coordinator: Coordinator
    ) {
        guard let view, host.parent == nil else { return }
        guard let parent = enclosingViewController(of: view) else { return }
        parent.addChild(host)
        host.didMove(toParent: parent)
        coordinator.parent = parent
    }

    private static func enclosingViewController(of view: UIView) -> UIViewController? {
        var responder: UIResponder? = view.next
        while let current = responder {
            if let controller = current as? UIViewController { return controller }
            responder = current.next
        }
        return nil
    }
}

@available(iOS 17.0, *)
private final class CardHostContainer: UIView {
    var onMoveToWindow: (() -> Void)?

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil { onMoveToWindow?() }
    }
}
