import SwiftUI

/// Files one downloaded video into a folder, or back to the top level. Folders exist while a
/// download uses them, so the only way to start one is here, with the video being filed.
@available(iOS 17.0, *)
struct DownloadFolderPickerSheet: View {
    let item: SavedItem
    let folders: [String]
    let onSelect: (String?) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var newFolderName = ""

    private var trimmedName: String {
        newFolderName.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button {
                        onSelect(nil)
                        dismiss()
                    } label: {
                        HStack {
                            Label("No folder", systemImage: "tray")
                            Spacer()
                            if item.folder == nil {
                                Image(systemName: "checkmark")
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    ForEach(folders, id: \.self) { folder in
                        Button {
                            onSelect(folder)
                            dismiss()
                        } label: {
                            HStack {
                                Label(folder, systemImage: "folder")
                                Spacer()
                                if item.folder == folder {
                                    Image(systemName: "checkmark")
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                } header: {
                    Text("Folders")
                }
                Section {
                    TextField("Folder name", text: $newFolderName)
                        .onSubmit(createFolder)
                    Button("Create Folder", action: createFolder)
                        .disabled(trimmedName.isEmpty)
                }
            }
            .navigationTitle("Move to Folder")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
            .presentationDetents([.medium, .large])
        }
    }

    private func createFolder() {
        guard !trimmedName.isEmpty else { return }
        onSelect(trimmedName)
        dismiss()
    }
}
