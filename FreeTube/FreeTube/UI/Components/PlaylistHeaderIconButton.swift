import SwiftUI

/// Quiet circular header action, sized with a channel page's subscribe control.
@available(iOS 17.0, *)
struct PlaylistHeaderIconButton: View {
    let systemImage: String
    let accessibilityLabel: String
    var progress: Double?
    let action: () -> Void

    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.primary)
                .frame(width: 34, height: 34)
                .background(Color.primary.opacity(0.12), in: Circle())
                .overlay { progressRing }
                .contentShape(Circle())
        }
        .buttonStyle(ResponsiveButtonStyle())
        .opacity(isEnabled ? 1 : 0.45)
        .accessibilityLabel(Text(accessibilityLabel))
    }

    @ViewBuilder
    private var progressRing: some View {
        if let progress {
            Circle()
                .trim(from: 0, to: min(max(progress, 0), 1))
                .stroke(Color.primary, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .padding(-3)
        }
    }
}