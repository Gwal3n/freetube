import SwiftUI
import UIKit

@available(iOS 17.0, *)
struct LibraryScreen: View {
    @Environment(AppNavigationRouter.self) private var navigationRouter
    @Environment(PlayerStateManager.self) private var player
    @AppStorage("showLibraryShelf") private var showLibraryShelf = true
    @AppStorage("showContinueWatchingMenu") private var showContinueWatchingMenu = true
    @AppStorage("libraryShelfContent") private var libraryShelfContentRaw = LibraryShelfContent.continueWatching.rawValue
    @AppStorage("recentLibraryVideoCount") private var recentLibraryVideoCount = 5
    @AppStorage("saveWatchHistory") private var saveWatchHistory = true
    @State private var localHistoryCount: Int?
    @State private var recentVideos: [WatchHistorySnapshot] = []
    @State private var resumableVideos: [WatchHistorySnapshot] = []
    @State private var localSubscriptions = LocalSubscriptionStore.shared
    @State private var savedMomentStore = SavedMomentStore.shared
    @State private var blocklist = VideoBlocklist.shared
    @State private var localPlaylistCount: Int?
    @State private var downloads = DownloadsStore.shared
    @State private var externalDestination: AppNavigationRequest.Destination?
    @State private var rootIsVisible = false
    @State private var didLoadRootData = false
    private let log = AppLog(subsystem: "com.leshko.freetube", category: "Navigation")

    var body: some View {
        List {
            localHistorySection
            downloadsSection
        }
        .scrollContentBackground(.hidden)
        .background(Color(uiColor: .systemBackground))
        .navigationTitle("Library")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    log.info("Library Settings button tapped")
                    NotificationCenter.default.post(name: .freetubeOpenSettings, object: nil)
                } label: {
                    Label("Settings", systemImage: "gearshape")
                }
            }
        }
        .navigationDestination(item: $externalDestination) { destination in
            switch destination {
            case .channel(let id):
                ChannelScreen(channelID: id)
                    .onAppear { log.info("Library channel destination appeared") }
            case .playlist(let id):
                PlaylistScreen(playlistID: id)
            case .localPlaylist(let id):
                LocalPlaylistScreen(playlistID: id)
            }
        }
        // Tie cold-start work to the visible root. A first navigation push cancels this task,
        // preventing late count/account mutations from invalidating the List mid-transition.
        .onAppear { rootIsVisible = true }
        .onDisappear { rootIsVisible = false }
        .task(id: rootIsVisible) {
            guard rootIsVisible else { return }
            if didLoadRootData {
                await loadHistorySummary()
            } else {
                await loadRootData()
            }
        }
        .pullToRefresh {
            await loadHistorySummary()
            localPlaylistCount = await localPlaylistCountFromStore()
        }
        .onReceive(NotificationCenter.default.publisher(for: .watchHistoryDidChange)) { _ in
            Task {
                await loadHistorySummary()
            }
        }
        .onChange(of: navigationRouter.library?.id, initial: true) { _, _ in
            guard let request = navigationRouter.library else { return }
            navigationRouter.library = nil
            log.info("Library external destination requested")
            externalDestination = request.destination
        }
        .onReceive(NotificationCenter.default.publisher(for: .localPlaylistsDidChange)) { _ in
            Task {
                let count = await localPlaylistCountFromStore()
                guard rootIsVisible else { return }
                localPlaylistCount = count
            }
        }
    }

    private func loadRootData() async {
        await loadHistorySummary()
        guard !Task.isCancelled, rootIsVisible else { return }
        let playlistCount = await localPlaylistCountFromStore()
        guard !Task.isCancelled, rootIsVisible else { return }
        localPlaylistCount = playlistCount

        didLoadRootData = true
    }

    private func loadHistorySummary() async {
        let count = await PersistenceWriter.shared.watchHistoryCount()
        let page = await PersistenceWriter.shared.fetchWatchHistory(offset: 0, limit: 100)
        guard !Task.isCancelled, rootIsVisible else { return }
        localHistoryCount = count
        recentVideos = page
        resumableVideos = page.filter { $0.resumableProgress != nil }
    }

    private func localPlaylistCountFromStore() async -> Int {
        let playlists = await LocalPlaylistService().playlists()
        return playlists.count
    }

    private var libraryShelfContent: LibraryShelfContent {
        LibraryShelfContent(rawValue: libraryShelfContentRaw) ?? .continueWatching
    }

    private var shelfEntries: [WatchHistorySnapshot] {
        let source = libraryShelfContent == .continueWatching ? resumableVideos : recentVideos
        return Array(source.filter {
            !$0.isHiddenFromCarousel
                && !blocklist.blocks(title: $0.title, channelID: $0.channelID, channelName: $0.channelName)
        }.prefix(max(3, min(recentLibraryVideoCount, 12))))
    }

    @ViewBuilder
    private var localHistorySection: some View {
        Section {
            NavigationLink {
                LocalHistoryScreen()
                    .onAppear { log.info("Library history destination appeared") }
            } label: {
                LibraryDestinationRow(
                    title: "History",
                    subtitle: countSubtitle(localHistoryCount, noun: "video"),
                    systemImage: "clock.arrow.circlepath"
                )
            }
            .tint(Color.primary)

            if !savedMomentStore.moments.isEmpty {
                NavigationLink {
                    SavedMomentsScreen { moment in
                        player.load(moment.video)
                    }
                } label: {
                    LibraryDestinationRow(
                        title: "Saved moments",
                        subtitle: countSubtitle(savedMomentStore.moments.count, noun: "moment"),
                        systemImage: "bookmark"
                    )
                }
                .tint(Color.primary)
            }

            if showContinueWatchingMenu {
                NavigationLink {
                    LocalHistoryScreen(mode: .continueWatching)
                } label: {
                    LibraryDestinationRow(
                        title: "Continue Watching",
                        subtitle: "Partially watched videos",
                        systemImage: "play.rectangle"
                    )
                }
                .tint(Color.primary)
            }

            NavigationLink {
                LocalSubscriptionsScreen()
                    .onAppear { log.info("Library subscriptions destination appeared") }
            } label: {
                LibraryDestinationRow(
                    title: "Subscriptions",
                    subtitle: countSubtitle(localSubscriptions.subscriptions.count, noun: "channel"),
                    systemImage: "person.2"
                )
            }
            .tint(Color.primary)

            NavigationLink {
                LocalPlaylistsScreen()
                    .onAppear { log.info("Library playlists destination appeared") }
            } label: {
                LibraryDestinationRow(
                    title: "Playlists",
                    subtitle: countSubtitle(localPlaylistCount, noun: "playlist"),
                    systemImage: "music.note.list"
                )
            }
            .tint(Color.primary)
        } header: {
            if saveWatchHistory && showLibraryShelf && !shelfEntries.isEmpty {
                videoShelf(libraryShelfContent.shelfTitle, entries: shelfEntries)
            }
        }
    }

    /// Always available here, independent of whether Downloads is also a root tab.
    @ViewBuilder
    private var downloadsSection: some View {
        Section {
            NavigationLink {
                DownloadsScreen(isEmbedded: true)
            } label: {
                LibraryDestinationRow(
                    title: "Downloads",
                    subtitle: countSubtitle(downloads.entries.count, noun: "video"),
                    systemImage: "arrow.down.circle"
                )
            }
            .tint(Color.primary)
        }
    }

    /// Drawn as the first section's header rather than as a row: grouped rows are masked to the
    /// section's rounded corners, which clipped the cards scrolling past the row's edges.
    private func videoShelf(_ title: String, entries: [WatchHistorySnapshot]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            ListSectionTitle(verbatim: title)
            ScrollView(.horizontal) {
                HStack(alignment: .top, spacing: 12) {
                    ForEach(entries) { entry in
                        LibraryVideoShelfCard(
                            entry: entry,
                            canMarkComplete: libraryShelfContent == .continueWatching
                        )
                    }
                }
                .padding(.vertical, 4)
            }
            .scrollIndicators(.hidden)
            .scrollClipDisabled()
        }
        .textCase(nil)
        // Zero leading inset puts the title and first card on the grouped cards' edge,
        // which is also where the large navigation title starts.
        .listRowInsets(EdgeInsets(top: 16, leading: 0, bottom: 14, trailing: 0))
    }

    /// Builds the "N videos" / "N playlists" subtitle. When the library response hasn't
    /// returned yet (count is nil), we render "—" rather than a hardcoded "0" so the user can
    /// tell "still loading" from "actually empty".
    private func countSubtitle(_ count: Int?, noun: String) -> String {
        guard let count else { return "—" }
        let plural = count == 1 ? noun : noun + "s"
        return "\(count) \(plural)"
    }
}
