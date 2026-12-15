import SwiftUI
import SwiftData
import UIKit

/// **Search** tab. Search suggestions, results, and local recent searches only; it deliberately
/// performs no home/trending feed request while idle.
/// Mac uses an inline field because `.searchable` collapses awkwardly there. iPhone and iPad use
@available(iOS 17.0, *)
struct HomeScreen: View {
    @Environment(AppNavigationRouter.self) private var navigationRouter
    @State private var searchModel = SearchViewModel()
    @State private var path: [AppNavigationRequest.Destination] = []
    @State private var isSearchPresented = false
    @State private var customRange: MediaFilterCustomRange?
    @Environment(\.modelContext) private var modelContext
    @Environment(PlayerStateManager.self) private var player
    @AppStorage("incognitoEnabled") private var incognitoEnabled = false
    @AppStorage("incognitoHideLibrary") private var incognitoHideLibrary = false
    private let navigationLog = AppLog(subsystem: "com.leshko.freetube", category: "Navigation")

    @Query(sort: \SearchHistoryEntry.searchedAt, order: .reverse) private var history: [SearchHistoryEntry]

    var body: some View {
        NavigationStack(path: $path) {
            VStack(spacing: 0) {
                if MacIntegration.isRunningOnMac {
                    MacInlineSearchField(query: $searchModel.query) {
                        Task { await runSearch() }
                    }
                }

                SearchContent(
                    model: searchModel,
                    onRunSearch: { query in
                        Task { await runSearch(query: query) }
                    },
                    onOpenDestination: openDestination,
                    onEditQuery: { query in
                        searchModel.query = query
                        isSearchPresented = true
                    },
                    onCustomUploaded: { customRange = .uploaded },
                    onCustomLength: { customRange = .length },
                    onCustomViews: { customRange = .views }
                )
            }
            .contentShape(Rectangle())
            .navigationTitle("Search")
            .toolbar {
                if incognitoEnabled && incognitoHideLibrary {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            NotificationCenter.default.post(name: .freetubeOpenSettings, object: nil)
                        } label: {
                            Image(systemName: "gearshape")
                        }
                        .accessibilityLabel("Settings")
                    }
                }
            }
            .sheet(item: $customRange) { range in
                switch range {
                case .uploaded:
                    SearchDateRangeSheet(range: searchModel.videoFilters.customUploadedRange) { selected in
                        searchModel.videoFilters.customUploadedRange = selected
                        searchModel.videoFilters.uploaded = .custom
                    }
                case .length:
                    SearchNumericRangeSheet(
                        kind: .duration,
                        range: searchModel.videoFilters.customLengthRange
                    ) { selected in
                        searchModel.videoFilters.customLengthRange = selected
                        searchModel.videoFilters.length = .custom
                    }
                case .views:
                    SearchNumericRangeSheet(
                        kind: .views,
                        range: searchModel.videoFilters.customViewsRange
                    ) { selected in
                        searchModel.videoFilters.customViewsRange = selected
                        searchModel.videoFilters.views = .custom
                    }
                }
            }
            .modifier(ConditionalSearchable(
                text: $searchModel.query,
                isPresented: $isSearchPresented,
                enabled: !MacIntegration.isRunningOnMac,
                prompt: "Search YouTube"
            ))
            .navigationDestination(for: AppNavigationRequest.Destination.self) { destination in
                switch destination {
                case .channel(let id):
                    ChannelScreen(channelID: id)
                        .onAppear { navigationLog.info("Search channel destination appeared") }
                case .playlist(let id):
                    PlaylistScreen(playlistID: id)
                        .onAppear { navigationLog.info("Search playlist destination appeared: \(id, privacy: .public)") }
                case .localPlaylist(let id): LocalPlaylistScreen(playlistID: id)
                }
            }
            .onSubmit(of: .search) {
                Task { await runSearch() }
            }
            .onChange(of: isSearchPresented) { _, isPresented in
                navigationLog.info("Search presentation changed: \(isPresented, privacy: .public)")
            }
            .onChange(of: path) { oldPath, newPath in
                navigationLog.info("Search path changed: \(oldPath.count, privacy: .public) → \(newPath.count, privacy: .public)")
            }
            .onChange(of: searchModel.query) { _, newValue in
                guard newValue.trimmingCharacters(in: .whitespaces).isEmpty else { return }
                searchModel.clearResults()
            }
            .onChange(of: navigationRouter.search?.id, initial: true) { _, _ in
                guard let request = navigationRouter.search else { return }
                navigationRouter.search = nil
                navigationLog.info("Search received player destination")
                openDestination(request.destination)
            }
        }
    }

    private func openDestination(_ destination: AppNavigationRequest.Destination) {
        navigationLog.info("Search destination requested: \(String(describing: destination), privacy: .public)")
        UIApplication.shared.sendAction(
            #selector(UIResponder.resignFirstResponder),
            to: nil,
            from: nil,
            for: nil
        )
        guard path.last != destination else {
            navigationLog.info("Search destination already current")
            return
        }
        path.append(destination)
        navigationLog.info("Search destination appended; path count=\(path.count, privacy: .public)")
    }

    private func runSearch() async {
        await runSearch(query: searchModel.query)
    }

    private func runSearch(query: String) async {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        searchModel.query = trimmed
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        if UserPreferences().recordsSearchHistory {
            if let existing = history.first(where: { $0.key == SearchHistoryEntry.key(for: trimmed) }) {
                existing.query = trimmed
                existing.searchedAt = .now
            } else {
                modelContext.insert(SearchHistoryEntry(query: trimmed))
            }
            let limit = RecentHistoryLimits.searchLimit()
            let newestFirst = FetchDescriptor<SearchHistoryEntry>(
                sortBy: [SortDescriptor(\.searchedAt, order: .reverse)]
            )
            if let entries = try? modelContext.fetch(newestFirst), entries.count > limit {
                for entry in entries.dropFirst(limit) {
                    modelContext.delete(entry)
                }
            }
            try? modelContext.save()
        }
        if let directVideo = searchModel.directVideo(from: trimmed) {
            searchModel.clearResults()
            isSearchPresented = false
            player.load(directVideo)
            await Task.yield()
            if let metadata = await searchModel.metadata(forDirectVideoID: directVideo.id) {
                player.enrichCurrentVideo(with: metadata)
            }
            return
        }
        await searchModel.submit()
    }

}
