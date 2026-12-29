import SwiftUI

import Kingfisher

@available(iOS 17.0, *)
struct DownloadDetailsSheet: View {
    let video: Video
    let onDownload: (VideoQuality) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("defaultDownloadQuality") private var defaultDownloadQualityRaw = VideoQuality.p360.rawValue
    @State private var model = DownloadOptionsViewModel()
    @State private var selectedQuality: VideoQuality = .auto
    @State private var audioOnly = false
    @State private var didStartDownload = false
    @State private var downloads = DownloadManager.shared
    @State private var folderStore = DownloadFolderStore.shared
    @State private var selectedFolder: String?
    @State private var newFolderName = ""
    @State private var showsNewFolderPrompt = false

    private let videoQualities: [VideoQuality] = [
        .auto, .p2160, .p1440, .p1080, .p720, .p480, .p360, .p240, .p144
    ]

    private var effectiveQuality: VideoQuality {
        audioOnly ? .audioOnly : selectedQuality
    }

    private var activeSnapshot: DownloadTaskSnapshot? {
        downloads.activeTasks.first { $0.videoID == video.id }
    }

    private var transferProgress: Double? {
        if case .downloading(let value) = activeSnapshot?.state { return value }
        return downloads.progressByVideoID[video.id]
    }

    private var isTransferring: Bool {
        if let snapshot = activeSnapshot {
            switch snapshot.state {
            case .queued, .preparing, .downloading, .paused: return true
            case .completed, .failed: return false
            }
        }
        return didStartDownload && downloads.localFile(for: video.id) == nil
    }

    private var isCompleted: Bool {
        if case .completed = activeSnapshot?.state { return true }
        return downloads.localFile(for: video.id) != nil
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack(alignment: .top, spacing: 14) {
                        KFImage(video.thumbnailURL)
                            .thumbnail(size: CGSize(width: 160, height: 90)) {
                                MediaStyle.placeholderFill
                            }
                            .resizable()
                            .scaledToFill()
                            .frame(width: 128, height: 72)
                            .background(MediaStyle.placeholderFill)
                            .clipShape(RoundedRectangle(cornerRadius: MediaStyle.thumbnailRadius, style: .continuous))
                            .mediaArtworkOutline()

                        VStack(alignment: .leading, spacing: 4) {
                            Text(video.title)
                                .appFont(.subheadline, weight: .semibold)
                                .lineLimit(3)
                            if !video.channelName.isEmpty {
                                Text(video.channelName)
                                    .appFont(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            if !video.durationString.isEmpty {
                                Text(verbatim: video.durationString)
                                    .appFont(.caption)
                                    .foregroundStyle(.secondary)
                                    .monospacedDigit()
                            }
                        }
                        Spacer(minLength: 0)
                    }
                    .listRowInsets(EdgeInsets(top: 12, leading: 16, bottom: 12, trailing: 16))
                }

                Section {
                    Toggle("Audio only", isOn: $audioOnly)
                        .disabled(isTransferring || isCompleted)
                    if !audioOnly {
                        Picker("Quality", selection: $selectedQuality) {
                            ForEach(videoQualities) { quality in
                                qualityLabel(quality)
                                    .tag(quality)
                            }
                        }
                        .disabled(isTransferring || isCompleted)
                    }
                    sizeRow
                    if !isCompleted {
                        folderMenu
                    }
                } header: {
                    Text("Options")
                }

                Section {
                    downloadAction
                }
            }
            // Pin the grouped style: list style is an inherited environment value, so the sheet
            // took the plain style of the feed or search list that presented it.
            .listStyle(.insetGrouped)
            .navigationTitle("Download")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(isCompleted ? "Done" : "Close") {
                        dismiss()
                    }
                }
            }
            .task {
                if selectedQuality == .auto,
                   let saved = VideoQuality(rawValue: defaultDownloadQualityRaw),
                   saved != .audioOnly {
                    selectedQuality = saved
                }
                selectedFolder = folderStore.pendingFolder(for: video.id)
                await model.loadEstimates(for: video)
            }
            .onChange(of: activeSnapshot?.id) { _, newID in
                // External cancel clears the row; return to the Download button.
                if didStartDownload, newID == nil, !isCompleted {
                    didStartDownload = false
                }
            }
            .alert("New Folder", isPresented: $showsNewFolderPrompt) {
                TextField("Folder name", text: $newFolderName)
                Button("Create") {
                    if let name = folderStore.create(newFolderName) {
                        selectedFolder = name
                    }
                    newFolderName = ""
                }
                Button("Cancel", role: .cancel) { newFolderName = "" }
            }
        }
        .presentationDetents([.medium, .large])
    }

    /// The picked option's size sits beside it: a Picker builds its rows once, before the
    /// estimates arrive, so a size inside a row never appeared.
    private var sizeRow: some View {
        LabeledContent("Size") {
            if let bytes = model.estimatedBytes[effectiveQuality] {
                Text(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .contentTransition(.numericText())
            } else if model.isLoading {
                Text(verbatim: "…")
                    .foregroundStyle(.secondary)
            } else {
                Text("Unavailable")
                    .foregroundStyle(.secondary)
            }
        }
        .accessibilityLabel("Size")
        .animation(reduceMotion ? nil : .default, value: model.estimatedBytes[effectiveQuality])
    }

    /// Folder selector. A menu rather than a Picker so "New Folder…" sits inside it, under a
    /// divider, instead of taking a row of its own.
    private var folderMenu: some View {
        Menu {
            Button {
                selectedFolder = nil
            } label: {
                folderOption(String(localized: "None"), isSelected: selectedFolder == nil)
            }
            ForEach(folderStore.allFolders, id: \.self) { folder in
                Button {
                    selectedFolder = folder
                } label: {
                    folderOption(folder, isSelected: selectedFolder == folder)
                }
            }
            Divider()
            Button {
                newFolderName = ""
                showsNewFolderPrompt = true
            } label: {
                Label("New Folder…", systemImage: "folder.badge.plus")
            }
        } label: {
            HStack {
                Text("Folder")
                    .foregroundStyle(.primary)
                Spacer()
                if let selectedFolder {
                    Text(verbatim: selectedFolder)
                        .foregroundStyle(.secondary)
                } else {
                    Text("None")
                        .foregroundStyle(.secondary)
                }
                Image(systemName: "chevron.up.chevron.down")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
        }
        .tint(.primary)
        .disabled(isTransferring)
    }

    @ViewBuilder
    private func folderOption(_ name: String, isSelected: Bool) -> some View {
        if isSelected {
            Label(name, systemImage: "checkmark")
        } else {
            Text(name)
        }
    }

    private func qualityLabel(_ quality: VideoQuality) -> some View {
        let title = quality == .auto
            ? String(localized: "Automatic (up to 1080p)")
            : String(localized: "Up to \(quality.displayName)")
        // One view per option — bare sibling Texts in a Picker become separate rows.
        return Text(title)
    }

    @ViewBuilder
    private var downloadAction: some View {
        if isCompleted {
            HStack {
                Label("Downloaded", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                Spacer()
                Button("Done") { dismiss() }
                    .fontWeight(.semibold)
            }
        } else if isTransferring {
            VStack(alignment: .leading, spacing: 10) {
                if let transferProgress {
                    ProgressView(value: transferProgress)
                        .animation(reduceMotion ? nil : .linear(duration: 0.2), value: transferProgress)
                    Text(verbatim: "\(max(1, Int((transferProgress * 100).rounded())))%")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                } else {
                    ProgressView()
                    Text("Preparing…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Button("Cancel download", role: .destructive) {
                    downloads.cancel(videoID: video.id)
                    didStartDownload = false
                }
            }
            .padding(.vertical, 4)
        } else {
            Button {
                didStartDownload = true
                folderStore.setPendingFolder(selectedFolder, for: video.id)
                onDownload(effectiveQuality)
            } label: {
                Text("Download")
                    .font(.body.weight(.semibold))
                    .frame(maxWidth: .infinity)
            }
        }
    }
}
