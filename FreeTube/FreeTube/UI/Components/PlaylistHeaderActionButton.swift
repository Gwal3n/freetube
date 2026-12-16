import SwiftUI

/// Playlist header action chrome, shared by public and on-device playlists.
@available(iOS 17.0, *)
struct PlaylistHeaderActionButton: View {
    enum Style {
        case primary
        case tonal
    }

    let title: String
    let systemImage: String
    var style: Style = .tonal
    let action: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: systemImage)
                    .font(.caption.weight(.bold))
                Text(title)
                    .font(.subheadline.weight(.semibold))
            }
            .foregroundStyle(foreground)
            .padding(.horizontal, 16)
            .frame(height: 34)
            .background(background, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(ResponsiveButtonStyle())
        .opacity(isEnabled ? 1 : 0.45)
        .accessibilityLabel(Text(title))
    }

    private var foreground: Color {
        switch style {
        case .primary: return colorScheme == .dark ? .black : .white
        case .tonal: return .primary
        }
    }

    private var background: AnyShapeStyle {
        switch style {
        case .primary: return AnyShapeStyle(colorScheme == .dark ? Color.white : Color.black)
        case .tonal: return AnyShapeStyle(Color.primary.opacity(0.12))
        }
    }
}