import SwiftUI

/// Quiet header action for a single glyph, matching the unbacked player controls.
@available(iOS 17.0, *)
struct PlaylistHeaderIconButton: View {
    let systemImage: String
    let accessibilityLabel: String
    var progress: Double?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.primary)
                .frame(width: 34, height: 34)
                .overlay { progressRing }
                .contentShape(Rectangle())
        }
        .buttonStyle(ResponsiveButtonStyle())
        .accessibilityLabel(Text(accessibilityLabel))
    }

    @ViewBuilder
    private var progressRing: some View {
        if let progress {
            Circle()
                .trim(from: 0, to: min(max(progress, 0), 1))
                .stroke(Color.primary, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .padding(4)
        }
    }
}