import SwiftUI

/// Playlist header action chrome, matching the channel header's subscribe capsule pair.
@available(iOS 17.0, *)
struct PlaylistHeaderActionButton: View {
    enum Style {
        case primary
        case tonal
    }

    let title: String?
    let systemImage: String
    let style: Style
    private let accessibilityLabel: String
    let action: () -> Void

    init(title: String, systemImage: String, style: Style = .tonal, action: @escaping () -> Void) {
        self.title = title
        self.systemImage = systemImage
        self.style = style
        accessibilityLabel = title
        self.action = action
    }

    init(systemImage: String, accessibilityLabel: String, style: Style = .tonal, action: @escaping () -> Void) {
        title = nil
        self.systemImage = systemImage
        self.style = style
        self.accessibilityLabel = accessibilityLabel
        self.action = action
    }

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: systemImage)
                    .font(title == nil ? .subheadline.weight(.semibold) : .footnote.weight(.semibold))
                if let title {
                    Text(title)
                        .font(.subheadline.weight(.semibold))
                }
            }
            .foregroundStyle(foreground)
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, horizontalPadding)
            .frame(width: title == nil ? 34 : nil, height: 34)
            .background(background, in: Capsule())
            .overlay {
                if style == .tonal {
                    Capsule()
                        .strokeBorder(Color.primary.opacity(colorScheme == .dark ? 0.16 : 0.08), lineWidth: 0.5)
                }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(ResponsiveButtonStyle())
        .opacity(isEnabled ? 1 : 0.4)
        .accessibilityLabel(Text(accessibilityLabel))
    }

    private var horizontalPadding: CGFloat {
        guard title != nil else { return 0 }
        return style == .primary ? 18 : 14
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
        case .tonal: return AnyShapeStyle(Color.primary.opacity(colorScheme == .dark ? 0.18 : 0.12))
        }
    }
}