import SwiftUI
import Kingfisher
import UIKit

@available(iOS 17.0, *)
struct LocalPlaylistsScreen: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(AppErrorPresenter.self) private var errorPresenter
    @State private var playlists: [LocalPlaylistSnapshot] = []
    @State private var hasLoaded = false
    @State private var showingCreate = false
    @State private var newTitle = ""
    @State private var editMode: EditMode = .inactive
    @State private var selectedPlaylistIDs = Set<String>()
    @State private var showingDeleteConfirmation = false
    @State private var editingPlaylist: LocalPlaylistSnapshot?
    @State private var pendingContextDeletion: LocalPlaylistSnapshot?
    @State private var searchText = ""
    @State private var videoSearchMatches: [String: String] = [:]
    @State private var completedVideoSearchQuery = ""
    @State private var isSearchingVideos = false
    @State private var searchRevision = 0
    @State private var playlistDownloads = PlaylistDownloadCoordinator.shared
    @State private var downloads = DownloadsStore.shared
    private let service = LocalPlaylistService()

    private var searchQuery: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        playlistDialogs
    }

    private var playlistList: some View {
        List(selection: editMode.isEditing ? $selectedPlaylistIDs : nil) {
            playlistSection("Personal", items: personalPlaylists, savedFromYouTube: false)
            playlistSection("Saved from YouTube", items: savedPlaylists, savedFromYouTube: true)
        }
    }

    private var searchContent: some View {
        playlistList
        .environment(\.editMode, $editMode)
        .initialContentLoading(hasLoaded: hasLoaded)
        .navigationTitle("Playlists")
        .searchable(text: $searchText, prompt: "Search playlists")
        .onChange(of: searchText) { _, newValue in
            if !newValue.isEmpty && editMode.isEditing { finishEditing() }
        }
        .overlay {
            emptyStateOverlay
        }
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                toolbarButtons
            }
        }
    }

    private var loadedContent: some View {
        searchContent
        .alert("New Playlist", isPresented: $showingCreate) {
            TextField("Playlist name", text: $newTitle)
            Button("Create") { Task { await create() } }
                .disabled(newTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            Button("Cancel", role: .cancel) { newTitle = "" }
        }
        .task {
            await reload()
            await LocalPlaylistHydrationCoordinator.shared.startIfNeeded()
        }
        .task(id: "\(searchRevision):\(searchText)") {
            let query = searchQuery
            if completedVideoSearchQuery != query {
                videoSearchMatches = [:]
                completedVideoSearchQuery = ""
            }
            guard !query.isEmpty else {
                isSearchingVideos = false
                return
            }
            isSearchingVideos = true
            do { try await Task.sleep(for: .milliseconds(250)) }
            catch { return }
            let matches = await service.playlistsMatchingVideo(query: query)
            guard !Task.isCancelled else { return }
            videoSearchMatches = matches
            completedVideoSearchQuery = query
            isSearchingVideos = false
        }
        .onReceive(NotificationCenter.default.publisher(for: .localPlaylistsDidChange)) { _ in
            Task { await reload() }
        }
    }

    private var playlistDialogs: some View {
        loadedContent
        .confirmationDialog(
            "Delete selected playlists?",
            isPresented: $showingDeleteConfirmation,
            titleVisibility: .visible
        ) {
            Button("Delete \(selectedPlaylistIDs.count) Playlists", role: .destructive) {
                Task { await deleteSelectedPlaylists() }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This removes the selected playlists and their saved entries.")
        }
        .confirmationDialog(
            "Delete playlist?",
            isPresented: Binding(
                get: { pendingContextDeletion != nil },
                set: { if !$0 { pendingContextDeletion = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Delete Playlist", role: .destructive) {
                guard let id = pendingContextDeletion?.id else { return }
                pendingContextDeletion = nil
                Task {
                    await service.delete(id: id)
                    await reload()
                }
            }
            Button("Cancel", role: .cancel) { pendingContextDeletion = nil }
        } message: {
            Text("This removes the playlist and its saved entries.")
        }
        .sheet(item: $editingPlaylist) { playlist in
            EditLocalPlaylistSheet(playlist: playlist) { title, description in
                await service.update(id: playlist.id, title: title, descriptionText: description)
                await reload()
            }
        }
    }

    @ViewBuilder
    private var emptyStateOverlay: some View {
        if hasLoaded && playlists.isEmpty {
            ContentUnavailableView(
                "No playlists",
                systemImage: "music.note.list"
            )
        } else if hasLoaded && personalPlaylists.isEmpty && savedPlaylists.isEmpty
                    && !searchQuery.isEmpty
                    && (isSearchingVideos || completedVideoSearchQuery != searchQuery) {
            ProgressView("Searching saved videos…")
        } else if hasLoaded && personalPlaylists.isEmpty && savedPlaylists.isEmpty {
            ContentUnavailableView.search(text: searchText)
        }
    }

    @ViewBuilder
    private var toolbarButtons: some View {
        if !editMode.isEditing {
            Button { showingCreate = true } label: {
                Image(systemName: "plus")
            }
            Button("Edit") { beginEditing() }
        } else {
            Button(role: .destructive) {
                showingDeleteConfirmation = true
            } label: {
                Image(systemName: "trash")
            }
            .disabled(selectedPlaylistIDs.isEmpty)
            Button("Done") { finishEditing() }
        }
    }

    private func reload() async {
        let loaded = await service.playlists()
        guard !Task.isCancelled else { return }
        playlists = loaded
        hasLoaded = true
        searchRevision &+= 1
    }

    private func create() async {
        let title = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return }
        _ = await service.create(title: title)
        newTitle = ""
        await reload()
    }

    @ViewBuilder
    private func playlistSection(
        _ title: String,
        items: [LocalPlaylistSnapshot],
        savedFromYouTube: Bool
    ) -> some View {
        if !items.isEmpty {
            Section(title) {
                let availableIDs = Set(downloads.entries.map(\.videoID))
                ForEach(items) { playlist in
                    playlistLink(playlist, availableIDs: availableIDs)
                }
                .onMove { source, destination in
                    guard searchText.isEmpty else { return }
                    movePlaylists(
                        in: items,
                        from: source,
                        to: destination,
                        savedFromYouTube: savedFromYouTube
                    )
                }
            }
        }
    }

    @ViewBuilder
    private func playlistLink(_ playlist: LocalPlaylistSnapshot, availableIDs: Set<String>) -> some View {
        NavigationLink {
            if playlist.isReferenceOnly, let sourceID = playlist.sourcePlaylistID {
                PlaylistScreen(playlistID: sourceID)
            } else {
                LocalPlaylistScreen(
                    playlistID: playlist.id,
                    initialSearchText: matchingVideoTitle(in: playlist) == nil ? "" : searchQuery
                )
            }
        } label: {
            playlistLabel(playlist, availableIDs: availableIDs)
        }
    }

    @ViewBuilder
    private func playlistLabel(_ playlist: LocalPlaylistSnapshot, availableIDs: Set<String>) -> some View {
        if editMode.isEditing {
            playlistRow(playlist, availableIDs: availableIDs)
        } else {
            playlistRow(playlist, availableIDs: availableIDs)
                .contextMenu {
                    if !playlist.isReferenceOnly {
                        Button { editingPlaylist = playlist } label: {
                            Label("Edit details", systemImage: "pencil")
                        }
                    }
                    if playlist.isSavedFromYouTube {
                        Button {
                            Task { await saveLocalCopy(playlist) }
                        } label: {
                            Label("Save a Local Copy", systemImage: "square.on.square")
                        }
                    } else {
                        Button {
                            Task { await duplicatePlaylist(playlist) }
                        } label: {
                            Label("Duplicate Playlist", systemImage: "doc.on.doc")
                        }
                    }
                    if let url = remoteURL(for: playlist) {
                        ShareLink(item: url) {
                            Label("Share playlist", systemImage: "square.and.arrow.up")
                        }
                        Button {
                            UIPasteboard.general.url = url
                        } label: {
                            Label("Copy link", systemImage: "link")
                        }
                    }
                    Divider()
                    Button(role: .destructive) { pendingContextDeletion = playlist } label: {
                        Label("Delete playlist", systemImage: "trash")
                    }
                } preview: {
                    PlaylistContextPreview(playlist: Playlist(
                        id: playlist.sourcePlaylistID ?? playlist.id,
                        title: playlist.title,
                        channelID: nil,
                        channelName: nil,
                        thumbnailURL: playlist.thumbnailURL,
                        videoCount: playlist.videoCount,
                        descriptionText: playlist.descriptionText,
                        isOwnedByUser: false
                    ), imageData: playlist.customArtworkData)
                }
        }
    }

    private func remoteURL(for playlist: LocalPlaylistSnapshot) -> URL? {
        guard let sourceID = playlist.sourcePlaylistID else { return nil }
        return Playlist(
            id: sourceID, title: playlist.title, channelID: nil, channelName: nil,
            thumbnailURL: playlist.thumbnailURL, videoCount: playlist.videoCount,
            descriptionText: playlist.descriptionText, isOwnedByUser: false
        ).youtubeURL
    }

    private func saveLocalCopy(_ playlist: LocalPlaylistSnapshot) async {
        do {
            try await service.saveLocalCopy(of: playlist)
        } catch {
            errorPresenter.present(ErrorState(from: error))
        }
    }

    private func duplicatePlaylist(_ playlist: LocalPlaylistSnapshot) async {
        await service.duplicatePlaylist(playlist)
    }

    private func playlistRow(_ playlist: LocalPlaylistSnapshot, availableIDs: Set<String>) -> some View {
        let downloaded = playlist.sourcePlaylistID.flatMap { playlistDownloads.manifest(for: $0) }
        let downloadedCount = downloaded?.videos.reduce(0) {
            $0 + (availableIDs.contains($1.id) ? 1 : 0)
        } ?? 0
        return HStack(spacing: 12) {
            playlistArtwork(playlist)
                .scaledToFill()
                .frame(width: 72, height: 44)
                .background(.quaternary)
                .clipShape(RoundedRectangle(cornerRadius: 6))
            VStack(alignment: .leading, spacing: 3) {
                Text(playlist.title).appFont(.body).lineLimit(1)
                Text("\(playlist.videoCount) \(playlist.videoCount == 1 ? "video" : "videos")")
                    .appFont(.caption).foregroundStyle(.secondary)
                if let matchingTitle = matchingVideoTitle(in: playlist) {
                    Text("Contains “\(matchingTitle)”")
                        .appFont(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                if playlist.isHydratingMetadata {
                    ProgressView(
                        value: Double(playlist.metadataHydrationProcessed),
                        total: Double(max(playlist.metadataHydrationTotal, 1))
                    )
                    .progressViewStyle(.linear)
                    Text("Resolving \(playlist.metadataHydrationProcessed) of \(playlist.metadataHydrationTotal)")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                } else if playlist.metadataHydrationFailures > 0 {
                    Label(
                        "\(playlist.metadataHydrationFailures) unavailable",
                        systemImage: "exclamationmark.circle"
                    )
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                }
                if playlist.isRefreshingMetadata {
                    ProgressView(
                        value: Double(playlist.metadataRefreshProcessed),
                        total: Double(playlist.metadataRefreshTotal)
                    )
                    .progressViewStyle(.linear)
                    Text("Refreshing \(playlist.metadataRefreshProcessed) of \(playlist.metadataRefreshTotal)")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }
            Spacer(minLength: 0)
            if let downloaded, downloadedCount > 0 {
                Image(systemName: downloadedCount == downloaded.videos.count && downloaded.isPrepared
                    ? "arrow.down.circle.fill" : "arrow.down.circle")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("\(downloadedCount) of \(downloaded.videos.count) downloaded")
            }
        }
    }

    @ViewBuilder
    private func playlistArtwork(_ playlist: LocalPlaylistSnapshot) -> some View {
        if let data = playlist.customArtworkData, let image = UIImage(data: data) {
            Image(uiImage: image).resizable()
        } else {
            KFImage(playlist.thumbnailURL)
                .thumbnail(size: CGSize(width: 72, height: 44)) {
                    Image(systemName: "music.note.list").foregroundStyle(.secondary)
                }
                .resizable()
        }
    }

    private var personalPlaylists: [LocalPlaylistSnapshot] {
        visiblePlaylists.filter { !$0.isSavedFromYouTube }
    }

    private var savedPlaylists: [LocalPlaylistSnapshot] {
        visiblePlaylists.filter(\.isSavedFromYouTube)
    }

    private var visiblePlaylists: [LocalPlaylistSnapshot] {
        let query = searchQuery
        guard !query.isEmpty else { return playlists }
        return playlists.filter {
            $0.title.localizedStandardContains(query)
                || ($0.descriptionText?.localizedStandardContains(query) ?? false)
                || (completedVideoSearchQuery == query && videoSearchMatches[$0.id] != nil)
        }
    }

    private func matchingVideoTitle(in playlist: LocalPlaylistSnapshot) -> String? {
        let query = searchQuery
        guard !query.isEmpty,
              completedVideoSearchQuery == query,
              !playlist.title.localizedStandardContains(query),
              !(playlist.descriptionText?.localizedStandardContains(query) ?? false) else { return nil }
        return videoSearchMatches[playlist.id]
    }

    private func movePlaylists(
        in items: [LocalPlaylistSnapshot],
        from source: IndexSet,
        to destination: Int,
        savedFromYouTube: Bool
    ) {
        var reordered = items
        reordered.move(fromOffsets: source, toOffset: destination)
        let personal = savedFromYouTube ? personalPlaylists : reordered
        let saved = savedFromYouTube ? reordered : savedPlaylists
        playlists = personal + saved
        Task { await service.reorderPlaylists(playlists.map(\.id)) }
    }

    private func deleteSelectedPlaylists() async {
        await service.delete(ids: selectedPlaylistIDs)
        selectedPlaylistIDs.removeAll()
        withAnimation(reduceMotion ? nil : InterfaceMotion.quick) { editMode = .inactive }
        await reload()
    }

    private func beginEditing() {
        withAnimation(reduceMotion ? nil : InterfaceMotion.quick) {
            selectedPlaylistIDs.removeAll()
            editMode = .active
        }
    }

    private func finishEditing() {
        withAnimation(reduceMotion ? nil : InterfaceMotion.quick) {
            editMode = .inactive
            selectedPlaylistIDs.removeAll()
        }
    }
}
