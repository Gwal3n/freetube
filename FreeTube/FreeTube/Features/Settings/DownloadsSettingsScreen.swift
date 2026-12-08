import SwiftUI

@available(iOS 17.0, *)
struct DownloadsSettingsScreen: View {
    @Environment(\.settingsToggleTint) private var settingsToggleTint
    let model: SettingsViewModel

    var body: some View {
        Form {
            Section {
                Picker("Default quality", selection: Bindable(model).defaultDownloadQuality) {
                    ForEach(VideoQuality.allCases) { quality in
                        switch quality {
                        case .auto:
                            Text("Automatic (up to 1080p)").tag(quality)
                        case .audioOnly:
                            Text("Audio only").tag(quality)
                        default:
                            Text("Up to \(quality.displayName)").tag(quality)
                        }
                    }
                }
                .settingsSearchRow("Default quality")
                Toggle("Allow cellular downloads", isOn: Bindable(model).allowCellularDownloads)
                    .tint(settingsToggleTint)
                    .settingsSearchRow("Allow cellular downloads")
            } header: {
                Text("Downloads")
            } footer: {
                DownloadsSettingsFooter()
            }
        }
        .scrollToSearchedSetting()
        .navigationTitle("Downloads")
        .navigationBarTitleDisplayMode(.inline)
    }
}
