import CoreFoundation
import Foundation
import SwiftData

@available(iOS 17.0, *)
@MainActor
final class AppBackupService {
    static let shared = AppBackupService()

    private let playlists = LocalPlaylistService()
    private let context = ModelContext(PersistenceController.sharedContainer)

    private init() {}

    func makeBackup() async throws -> AppBackup {
        var playlistRecords: [AppBackup.PlaylistRecord] = []
        for playlist in await playlists.playlists() {
            guard let details = await playlists.details(id: playlist.id) else { continue }
            playlistRecords.append(AppBackup.PlaylistRecord(
                localID: playlist.id,
                title: playlist.title,
                descriptionText: playlist.descriptionText,
                sourcePlaylistID: playlist.sourcePlaylistID,
                videos: details.videos,
                customArtworkData: playlist.customArtworkData,
                isReferenceOnly: playlist.isReferenceOnly,
                referenceVideoCount: playlist.isReferenceOnly ? playlist.videoCount : nil,
                referenceThumbnailURL: playlist.isReferenceOnly ? playlist.thumbnailURL : nil,
                copiedFromPlaylistID: playlist.copiedFromPlaylistID
            ))
        }

        let searches = (try? context.fetch(FetchDescriptor<SearchHistoryEntry>())) ?? []
        let favoriteVideos = (try? context.fetch(FetchDescriptor<FavoriteVideo>())) ?? []
        let favoritePlaylists = (try? context.fetch(FetchDescriptor<FavoritePlaylist>())) ?? []
        var backup = AppBackup(
            formatVersion: 1,
            exportedAt: .now,
            settings: exportedSettings(),
            subscriptions: LocalSubscriptionStore.shared.subscriptions,
            playlists: playlistRecords,
            watchHistory: await PersistenceWriter.shared.allWatchHistory(),
            searchHistory: searches.map { .init(query: $0.query, searchedAt: $0.searchedAt) },
            favoriteVideos: favoriteVideos.map {
                .init(videoID: $0.videoID, title: $0.title, channelName: $0.channelName, thumbnailURL: $0.thumbnailURL, savedAt: $0.savedAt)
            },
            favoritePlaylists: favoritePlaylists.map {
                .init(playlistID: $0.playlistID, title: $0.title, channelName: $0.channelName, thumbnailURL: $0.thumbnailURL, videoCount: $0.videoCount, savedAt: $0.savedAt)
            }
        )
        backup.subscriptionGroups = LocalSubscriptionGroupStore.shared.groups
        backup.savedMoments = SavedMomentStore.shared.moments
        return backup
    }

    func encode(_ backup: AppBackup) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(backup)
    }

    func decode(_ data: Data) throws -> AppBackup {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let backup = try decoder.decode(AppBackup.self, from: data)
        guard backup.formatVersion == 1 else { throw BackupError.unsupportedVersion }
        return backup
    }

    func restore(_ backup: AppBackup) async throws {
        guard backup.formatVersion == 1 else { throw BackupError.unsupportedVersion }

        let existing = await playlists.playlists()
        await playlists.delete(ids: Set(existing.map(\.id)))
        var restoredPlaylistIDs: [String] = []
        var remappedLocalPlaylistIDs: [String: String] = [:]
        for playlist in backup.playlists {
            let id = await LocalPlaylistWriter.shared.replace(
                title: playlist.title,
                descriptionText: playlist.descriptionText,
                sourcePlaylistID: playlist.sourcePlaylistID,
                videos: playlist.videos,
                isReferenceOnly: playlist.isReferenceOnly ?? false,
                referenceVideoCount: playlist.referenceVideoCount,
                referenceThumbnailURL: playlist.referenceThumbnailURL,
                copiedFromPlaylistID: playlist.copiedFromPlaylistID
            )
            await playlists.setArtwork(id: id, data: playlist.customArtworkData)
            restoredPlaylistIDs.append(id)
            if let oldID = playlist.localID {
                remappedLocalPlaylistIDs[oldID] = id
            }
        }
        await playlists.reorderPlaylists(restoredPlaylistIDs)
        await PersistenceWriter.shared.replaceWatchHistory(
            with: backup.watchHistory,
            remappedLocalPlaylistIDs: remappedLocalPlaylistIDs
        )

        replaceSwiftData(backup)
        LocalSubscriptionStore.shared.replaceAll(with: backup.subscriptions)
        LocalSubscriptionGroupStore.shared.replaceAll(
            with: backup.subscriptionGroups ?? [],
            validChannelIDs: Set(backup.subscriptions.map(\.id))
        )
        // An older backup cannot describe this newer collection. Keep current moments in that
        // case; a new backup exports an explicit empty array when the user has none.
        if let savedMoments = backup.savedMoments {
            SavedMomentStore.shared.replaceAll(with: savedMoments)
        }
        restoreSettings(backup.settings)
        VideoBlocklist.shared.reload()
        HiddenCommentAuthorsStore.shared.reload()
    }

    private func replaceSwiftData(_ backup: AppBackup) {
        for item in (try? context.fetch(FetchDescriptor<SearchHistoryEntry>())) ?? [] { context.delete(item) }
        for item in (try? context.fetch(FetchDescriptor<FavoriteVideo>())) ?? [] { context.delete(item) }
        for item in (try? context.fetch(FetchDescriptor<FavoritePlaylist>())) ?? [] { context.delete(item) }
        try? context.save()
        // Backups from before the key existed can hold case-only duplicates; keep the first.
        var seenSearchKeys = Set<String>()
        for item in backup.searchHistory where seenSearchKeys.insert(SearchHistoryEntry.key(for: item.query)).inserted {
            context.insert(SearchHistoryEntry(query: item.query, searchedAt: item.searchedAt))
        }
        for item in backup.favoriteVideos {
            context.insert(FavoriteVideo(videoID: item.videoID, title: item.title, channelName: item.channelName, thumbnailURL: item.thumbnailURL, savedAt: item.savedAt))
        }
        for item in backup.favoritePlaylists {
            context.insert(FavoritePlaylist(playlistID: item.playlistID, title: item.title, channelName: item.channelName, thumbnailURL: item.thumbnailURL, videoCount: item.videoCount, savedAt: item.savedAt))
        }
        try? context.save()
    }

    private func exportedSettings() -> [String: AppBackup.SettingValue] {
        let defaults = UserDefaults.standard
        return Dictionary(uniqueKeysWithValues: Self.settingKeys.compactMap { key in
            guard let value = defaults.object(forKey: key) else { return nil }
            if let value = value as? String { return (key, .text(value)) }
            if let value = value as? NSNumber {
                return CFGetTypeID(value) == CFBooleanGetTypeID()
                    ? (key, .boolean(value.boolValue))
                    : (key, value.doubleValue.rounded() == value.doubleValue
                        ? .integer(value.intValue)
                        : .number(value.doubleValue))
            }
            return nil
        })
    }

    private func restoreSettings(_ settings: [String: AppBackup.SettingValue]) {
        let defaults = UserDefaults.standard
        for key in Self.settingKeys { defaults.removeObject(forKey: key) }
        for (key, value) in settings where Self.settingKeys.contains(key) {
            switch value {
            case .boolean(let value): defaults.set(value, forKey: key)
            case .integer(let value): defaults.set(value, forKey: key)
            case .number(let value): defaults.set(value, forKey: key)
            case .text(let value): defaults.set(value, forKey: key)
            }
        }
        if settings["saveRecentChannels"] == nil {
            defaults.set(defaults.object(forKey: "saveSearchHistory") as? Bool ?? true,
                         forKey: "saveRecentChannels")
        }
    }

    private static let settingKeys: Set<String> = [
        "addToHistoryWhenOpened", "allowAudioMixing", "allowCellularDownloads", "appAccentPreset", "appFontPreset",
        "automaticFeedRefreshEnabled", "automaticFeedRefreshInterval", "automaticFeedViewCountsEnabled", "automaticFeedViewCountInterval", "autoLoadMoreFeedItems", "autoLoadMoreSearchItems", "autoLoadMoreComments", "cacheRecentVideoContent", "cellularPlaybackQuality",
        "spaceSubscriptionFeedVideos", "feedChannelSpacing", "feedGroupSpacing", "feedSpacingMaximumShiftHours", "feedSuggestionsEnabled", "feedSuggestionDensity", "feedVideoFilter",
        "com.leshko.freetube.videoBlocklist.v1",
        "com.leshko.freetube.hiddenCommentAuthors.v1",
        "appearanceMode", "useAccentTheme", "accentNavigationOnly", "appCustomAccentHex", "tabBarOrder", "showTabBarLabels", "showLibraryTab", "showDownloadsTab", "showSearchTab", "showSettingsTab", "autoplayNext", "cacheRecentChannelContent", "captionBackgroundEnabled", "captionTextScale",
        "verticalSwipeFullscreen", "verticalSwipeAdjustments",
        "customDoubleTapSeekSeconds", "customPlaybackSpeeds", "playbackSpeedChoices", "sleepTimerMinuteChoices", "defaultDownloadQuality", "defaultPlaybackRate", "doubleTapSeekSeconds", "centerTapPlayPauseEnabled", "formattedCaptions",
        "floatingPlayerWidth", "floatingPlayerCorner", "floatingPlayerVerticalFraction",
        "com.leshko.freetube.deArrowTitles", "com.leshko.freetube.deArrowThumbnails",
        "com.leshko.freetube.deArrowRandomThumbnails", "com.leshko.freetube.deArrowShowOriginalToggle",
        "hiddenPlayerTopControls", "historyRetentionPolicy", "holdForSpeedEnabled", "holdSpeedRate", "horizontalSwipeToSeekEnabled",
        "largeSubscriptionFeedThumbnails",
        "incognitoEnabled", "incognitoSkipSearchHistory", "incognitoSkipWatchHistory", "incognitoSkipWatchProgress",
        "incognitoHideWatchProgress", "incognitoHideFeed", "incognitoHideLibrary",
        "logToFile", "playerScrollDiagnosticsEnabled", "manualQueue",
        "playerControlLayout", "playerMoreMenuDividers", "playerTopControlOrder", "playerScrubberColorMode", "playerScrubberCustomHex", "scrubberChapterHighlight", "playerPanelSectionOrder",
        "libraryShelfContent", "leftFullscreenSwipeAction", "recentLibraryVideoCount", "rightFullscreenSwipeAction",
        "preferredQuality", "prefetchVideoDetails", "rememberFloatingPlayerPlacement", "resumeAfterAudioInterruption",
        "saveSearchHistory", "saveRecentChannels", "recentChannelsJSON", "recentSearchLimit", "recentChannelLimit", "saveWatchHistory", "seekPreviewStyle", "holdSpeedIndicatorStyle", "holdSpeedIndicatorAutoHide", "holdSpeedIndicatorHideDelay", "showChannelAboutTab", "showChannelLiveTab", "showPlayerDownloadButton", "showPlayerSaveButton", "showPlayerShareButton",
        "showChannelPlaylistsTab", "showChannelShortsTab", "showComments", "pinCommentsHeading", "portraitOrientationLock", "pinUpNextHeading", "pinQueueHeading", "showDescription", "showCollapsedDescriptionPreview", "showFeedChannelAvatars", "showFeedFilterButton", "showFeaturedCommentPreview", "featuredCommentsNearPlaybackOnly",
        "showCommentAuthorPhotos", "openCommentAuthorChannels", "openFeedChannelsOnTap", "openUpNextChannelsOnTap",
        "showContinueWatchingMenu", "showHistoryProgressBars", "watchProgressColorMode", "watchProgressCustomHex", "finishedVideoIndicator", "transportButtonMode", "transportSeekSeconds", "showLibraryShelf", "showNewSubscriptionUploads", "showSearchSuggestions", "showSubscriptionFeedTab", "showUpNext", "sponsorBlockEnabled",
        "sponsorBlockHighlightBehavior", "sponsorBlockInteractionBehavior",
        "sponsorBlockExclusiveAccessBehavior", "sponsorBlockPreviewBehavior",
        "sponsorBlockHookBehavior", "sponsorBlockChapterBehavior",
        "sponsorBlockMusicOfftopicBehavior", "sponsorBlockFillerBehavior",
        "sponsorBlockIntroBehavior", "sponsorBlockOutroBehavior",
        "sponsorBlockSelfPromotionBehavior",
        "sponsorBlockColorOverridesJSON", "sponsorBlockMinimumSkipSeconds", "sponsorBlockNoticeSeconds",
        "sponsorBlockShowFullVideoSeekStripe",
        "sponsorBlockChannelWhitelistJSON",
        "sponsorBlockSponsorBehavior", "upNextInitialCount", "upNextRowSize",
        "showUpNextChannelAvatars"
    ]

    enum BackupError: LocalizedError {
        case unsupportedVersion
        var errorDescription: String? { "This backup was created by an unsupported app version." }
    }
}
