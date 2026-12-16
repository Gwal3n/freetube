import SwiftUI

@available(iOS 17.0, *)
struct PlaylistDescriptionBlock: View {
    let descriptionText: String
    @Binding var isExpanded: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(descriptionText)
                .appFont(.footnote)
                .foregroundStyle(.secondary)
                .lineLimit(isExpanded ? nil : 2)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)

            if showsToggle {
                Button {
                    withAnimation(reduceMotion ? nil : InterfaceMotion.content) {
                        isExpanded.toggle()
                    }
                } label: {
                    Text(isExpanded ? "Less" : "More")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.primary)
                        .frame(minHeight: MediaStyle.actionSize)
                        .contentShape(Rectangle())
                }
                .buttonStyle(ResponsiveButtonStyle())
                .padding(.top, -10)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal)
    }

    private var showsToggle: Bool {
        isExpanded || descriptionText.count > 110
    }
}
