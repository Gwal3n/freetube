import Foundation
import OSLog
import YouTubeKit

struct ChannelTab<Item: Sendable>: Sendable {
    let items: [Item]
    let continuationToken: String?
}

struct ChannelDetails: Sendable {
    let channel: Channel
    let videos: ChannelTab<Video>
    let shorts: ChannelTab<Video>
    let directs: ChannelTab<Video>
    let playlists: ChannelTab<Playlist>
}

protocol ChannelServicing: Sendable {
    func fetchChannel(id: String) async throws -> ChannelDetails
    func fetchChannelMetadata(id: String) async throws -> Channel
    func fetchChannelAvatar(id: String) async -> URL?
    func fetchLatestVideos(channelID: String) async throws -> [Video]
    func fetchVideos(channelID: String, sort: ChannelVideoSort) async throws -> ChannelTab<Video>
    func fetchVideosNextPage(channelID: String, sort: ChannelVideoSort) async throws -> ChannelTab<Video>
    func fetchVideosNextPage(channelID: String) async throws -> ChannelTab<Video>
    func fetchShortsNextPage(channelID: String) async throws -> ChannelTab<Video>
    func fetchDirectsNextPage(channelID: String) async throws -> ChannelTab<Video>
    func fetchPlaylistsNextPage(channelID: String) async throws -> ChannelTab<Playlist>
}

extension ChannelServicing {
    func fetchChannelAvatar(id: String) async -> URL? { nil }
}

nonisolated final class ChannelService: ChannelServicing {
    private let client: YouTubeKitClient
    private let videosFallback: ChannelVideosFallbackService
    private let log = AppLog(subsystem: "com.leshko.freetube", category: "ChannelService")

    private actor ResponseCache {
        private var cache: [String: ChannelInfosResponse] = [:]
        func get(_ id: String) -> ChannelInfosResponse? { cache[id] }
        func set(_ id: String, _ response: ChannelInfosResponse) { cache[id] = response }
    }
    private let cache = ResponseCache()

    nonisolated init(client: YouTubeKitClient = .shared) {
        self.client = client
        self.videosFallback = ChannelVideosFallbackService(client: client)
    }

    func fetchChannel(id: String) async throws -> ChannelDetails {
        log.info("fetchChannel(\(id, privacy: .public))")
        let response: ChannelInfosResponse
        do {
            response = try await ChannelInfosResponse.sendThrowingRequest(
                youtubeModel: client.model,
                data: [.browseId: id]
            )
        } catch {
            log.error("ChannelInfosResponse failed for \(id, privacy: .public): \(String(describing: error), privacy: .public)")
            throw YouTubeServiceError.network(error)
        }

        let channel = mapChannel(from: response, channelID: id)

        // Concurrent secondary tabs, merged into the cached response.
        async let videosResult = fetchSecondaryTab(response: response, type: .videos, channelID: id)
        async let shortsResult = fetchSecondaryTab(response: response, type: .shorts, channelID: id)
        async let directsResult = fetchSecondaryTab(response: response, type: .directs, channelID: id)
        async let playlistsResult = fetchSecondaryTab(response: response, type: .playlists, channelID: id)

        let (videosTab, shortsTab, directsTab, playlistsTab) = await (videosResult, shortsResult, directsResult, playlistsResult)

        // Pagination operates on this merged response, so keep the per-tab results.
        var merged = response
        merge(into: &merged, from: videosTab.source)
        merge(into: &merged, from: shortsTab.source)
        merge(into: &merged, from: directsTab.source)
        merge(into: &merged, from: playlistsTab.source)
        await cache.set(id, merged)

        let avatar = channel.thumbnailURL
            ?? videosTab.videoTab.items.lazy.compactMap(\.channelThumbnailURL).first
            ?? shortsTab.videoTab.items.lazy.compactMap(\.channelThumbnailURL).first
            ?? directsTab.videoTab.items.lazy.compactMap(\.channelThumbnailURL).first
        if avatar == nil {
            log.notice("Channel \(id, privacy: .public) has no avatar in header or video rows")
        }
        return ChannelDetails(
            channel: channel.withThumbnailURL(avatar),
            videos: videosTab.videoTab,
            shorts: shortsTab.videoTab,
            directs: directsTab.videoTab,
            playlists: extractPlaylistTab(from: merged)
        )
    }

    /// Fetches only the channel header, skipping the four content-tab requests.
    func fetchChannelMetadata(id: String) async throws -> Channel {
        log.info("fetchChannelMetadata(\(id, privacy: .public))")
        do {
            let response = try await ChannelInfosResponse.sendThrowingRequest(
                youtubeModel: client.model,
                data: [.browseId: id]
            )
            return mapChannel(from: response, channelID: id)
        } catch {
            log.error("Channel metadata failed for \(id, privacy: .public): \(String(describing: error), privacy: .public)")
            throw YouTubeServiceError.network(error)
        }
    }

    func fetchChannelAvatar(id: String) async -> URL? {
        await ChannelAvatarService().fetchAvatar(id: id)
    }

    /// Fetches only the Videos tab's first page, for the subscription feed.
    func fetchLatestVideos(channelID: String) async throws -> [Video] {
        log.info("fetchLatestVideos(\(channelID, privacy: .public))")
        let response: ChannelInfosResponse
        do {
            response = try await ChannelInfosResponse.sendThrowingRequest(
                youtubeModel: client.model,
                data: [.browseId: channelID]
            )
        } catch {
            log.error("Feed channel request failed for \(channelID, privacy: .public): \(String(describing: error), privacy: .public)")
            throw YouTubeServiceError.network(error)
        }
        let result = await fetchSecondaryTab(response: response, type: .videos, channelID: channelID)
        if result.didFail {
            throw YouTubeServiceError.unknown(NSError(
                domain: "ChannelService",
                code: -3,
                userInfo: [NSLocalizedDescriptionKey: "The channel Videos tab could not be loaded."]
            ))
        }
        return result.videoTab.items
    }

    // MARK: - Pagination

    func fetchVideos(channelID: String, sort: ChannelVideoSort) async throws -> ChannelTab<Video> {
        let key = sortedVideosCacheKey(channelID: channelID, sort: sort)
        log.info("fetchVideos(\(channelID, privacy: .public), sort=\(sort.rawValue, privacy: .public))")
        return try await videosFallback.fetchVideos(
            channelID: channelID,
            params: sort.requestParameters,
            cacheKey: key,
            sort: sort
        )
    }

    func fetchVideosNextPage(channelID: String, sort: ChannelVideoSort) async throws -> ChannelTab<Video> {
        let key = sortedVideosCacheKey(channelID: channelID, sort: sort)
        guard let page = try await videosFallback.fetchContinuation(channelID: channelID, cacheKey: key) else {
            return ChannelTab(items: [], continuationToken: nil)
        }
        return page
    }

    private func sortedVideosCacheKey(channelID: String, sort: ChannelVideoSort) -> String {
        "\(channelID)|videos|\(sort.rawValue)"
    }

    func fetchVideosNextPage(channelID: String) async throws -> ChannelTab<Video> {
        // Keep the initial fetch's decoder for pagination; mixing decoders would dead-end.
        if await videosFallback.hasPendingContinuation(channelID: channelID) {
            if let tab = try await videosFallback.fetchContinuation(channelID: channelID) {
                return tab
            }
        }
        return try await fetchVideoContinuation(channelID: channelID, type: ChannelInfosResponse.Videos.self, requestType: .videos)
    }

    func fetchShortsNextPage(channelID: String) async throws -> ChannelTab<Video> {
        try await fetchVideoContinuation(channelID: channelID, type: ChannelInfosResponse.Shorts.self, requestType: .shorts)
    }

    func fetchDirectsNextPage(channelID: String) async throws -> ChannelTab<Video> {
        if await videosFallback.hasPendingContinuation(channelID: channelID, cacheKey: directsFallbackCacheKey(channelID)) {
            if let tab = try await videosFallback.fetchContinuation(channelID: channelID, cacheKey: directsFallbackCacheKey(channelID)) {
                return tab
            }
        }
        return try await fetchVideoContinuation(channelID: channelID, type: ChannelInfosResponse.Directs.self, requestType: .directs)
    }

    private func directsFallbackCacheKey(_ channelID: String) -> String {
        "\(channelID)|directs"
    }

    func fetchPlaylistsNextPage(channelID: String) async throws -> ChannelTab<Playlist> {
        guard var response = await cache.get(channelID) else {
            throw YouTubeServiceError.unknown(NSError(domain: "ChannelService", code: -2, userInfo: [NSLocalizedDescriptionKey: "No cached channel response"]))
        }
        guard let token = response.channelContentContinuationStore[.playlists] ?? nil, !token.isEmpty else {
            return ChannelTab(items: [], continuationToken: nil)
        }
        let continuation: ChannelInfosResponse.ContentContinuation<ChannelInfosResponse.Playlists>
        do {
            continuation = try await response.getChannelContentContinuationThrowing(ChannelInfosResponse.Playlists.self, youtubeModel: client.model)
        } catch {
            log.error("playlist continuation failed: \(String(describing: error), privacy: .public)")
            throw YouTubeServiceError.network(error)
        }
        response.mergeListableChannelContentContinuation(continuation)
        await cache.set(channelID, response)

        let newItems = (continuation.contents?.items ?? []).compactMap { ($0 as? YTPlaylist).map(Mappers.playlist(from:)) }
        return ChannelTab(items: newItems, continuationToken: continuation.newContinuationToken)
    }

    /// Continuation for a video tab; the concrete YouTubeKit type picks the decoder.
    private func fetchVideoContinuation<T: ListableChannelContent>(
        channelID: String,
        type: T.Type,
        requestType: ChannelInfosResponse.RequestTypes
    ) async throws -> ChannelTab<Video> {
        guard var response = await cache.get(channelID) else {
            throw YouTubeServiceError.unknown(NSError(domain: "ChannelService", code: -2, userInfo: [NSLocalizedDescriptionKey: "No cached channel response"]))
        }
        guard let token = response.channelContentContinuationStore[requestType] ?? nil, !token.isEmpty else {
            return ChannelTab(items: [], continuationToken: nil)
        }
        let continuation: ChannelInfosResponse.ContentContinuation<T>
        do {
            continuation = try await response.getChannelContentContinuationThrowing(T.self, youtubeModel: client.model)
        } catch {
            log.error("\(String(describing: requestType), privacy: .public) continuation failed: \(String(describing: error), privacy: .public)")
            throw YouTubeServiceError.network(error)
        }
        response.mergeListableChannelContentContinuation(continuation)
        await cache.set(channelID, response)

        let channelName = response.name ?? ""
        let channelID2 = response.channelId ?? channelID
        let channelThumb = Mappers.bestThumbnailURL(response.avatarThumbnails)
        let newVideos: [Video] = (continuation.contents?.items ?? []).compactMap { item -> Video? in
            guard let yt = item as? YTVideo, let v = Mappers.video(from: yt) else { return nil }
            return Video(
                id: v.id,
                title: v.title,
                channelID: v.channelID.isEmpty ? channelID2 : v.channelID,
                channelName: v.channelName.isEmpty ? channelName : v.channelName,
                channelThumbnailURL: v.channelThumbnailURL ?? channelThumb,
                thumbnailURL: v.thumbnailURL,
                duration: v.duration,
                viewCount: v.viewCount,
                publishedAt: v.publishedAt,
                publishedRelative: v.publishedRelative,
                descriptionSnippet: v.descriptionSnippet,
                isLive: v.isLive,
                isShort: requestType == .shorts
            )
        }
        return ChannelTab(items: newVideos, continuationToken: continuation.newContinuationToken)
    }

    // MARK: - Mapping helpers

    private func mapChannel(from response: ChannelInfosResponse, channelID: String) -> Channel {
        let id = response.channelId ?? channelID
        let name = response.name ?? ""
        let handle = response.handle
        let thumb = Mappers.bestThumbnailURL(response.avatarThumbnails)
        let banner = Mappers.bestThumbnailURL(response.bannerThumbnails)
        let subCount = Mappers.parseAbbreviatedCount(response.subscriberCount)
        let videoCount = Mappers.parseAbbreviatedCount(response.videoCount)
        // Use only the device-local subscription state, never YouTube's account flag.
        let isSubscribed = LocalSubscriptionStore.containsPersisted(id)
        return Channel(
            id: id,
            name: name,
            handle: handle,
            thumbnailURL: thumb,
            bannerURL: banner,
            subscriberCount: subCount,
            videoCount: videoCount,
            isSubscribed: isSubscribed,
            descriptionText: response.shortDescription
        )
    }

    /// Maps tab items to `Video`, backfilling channel name/ID.
    private func extractVideoTab(from response: ChannelInfosResponse, type: ChannelInfosResponse.RequestTypes) -> ChannelTab<Video> {
        guard let content = response.channelContentStore[type] as? (any ListableChannelContent) else {
            log.notice("[channel] extractVideoTab \(String(describing: type), privacy: .public) — store entry missing or not ListableChannelContent")
            return ChannelTab(items: [], continuationToken: nil)
        }
        let channelName = response.name ?? ""
        let channelID = response.channelId ?? ""
        let channelThumb = Mappers.bestThumbnailURL(response.avatarThumbnails)
        let videos: [Video] = content.items.compactMap { item -> Video? in
            guard let yt = item as? YTVideo, let v = Mappers.video(from: yt) else { return nil }
            return Video(
                id: v.id,
                title: v.title,
                channelID: v.channelID.isEmpty ? channelID : v.channelID,
                channelName: v.channelName.isEmpty ? channelName : v.channelName,
                channelThumbnailURL: v.channelThumbnailURL ?? channelThumb,
                thumbnailURL: v.thumbnailURL,
                duration: v.duration,
                viewCount: v.viewCount,
                publishedAt: v.publishedAt,
                publishedRelative: v.publishedRelative,
                descriptionSnippet: v.descriptionSnippet,
                isLive: v.isLive,
                isShort: type == .shorts
            )
        }
        if content.items.count != videos.count {
            log.notice("[channel] extractVideoTab \(String(describing: type), privacy: .public) — raw=\(content.items.count, privacy: .public) decoded=\(videos.count, privacy: .public) (some items dropped)")
        }
        let continuation = response.channelContentContinuationStore[type] ?? nil
        return ChannelTab(items: videos, continuationToken: continuation)
    }

    private func extractPlaylistTab(from response: ChannelInfosResponse) -> ChannelTab<Playlist> {
        guard let content = response.channelContentStore[.playlists] as? (any ListableChannelContent) else {
            return ChannelTab(items: [], continuationToken: nil)
        }
        let playlists = content.items.compactMap { ($0 as? YTPlaylist).map(Mappers.playlist(from:)) }
        let continuation = response.channelContentContinuationStore[.playlists] ?? nil
        return ChannelTab(items: playlists, continuationToken: continuation)
    }

    private struct SecondaryFetchResult {
        let videoTab: ChannelTab<Video>
        let source: ChannelInfosResponse
        let didFail: Bool
    }

    private func fetchSecondaryTab(
        response: ChannelInfosResponse,
        type: ChannelInfosResponse.RequestTypes,
        channelID: String
    ) async -> SecondaryFetchResult {
        let primary: SecondaryFetchResult
        if response.channelContentStore[type] != nil {
            primary = SecondaryFetchResult(videoTab: extractVideoTab(from: response, type: type), source: response, didFail: false)
        } else {
            var mutable = response
            if mutable.requestParams[type] == nil, let fallback = Self.fallbackTabParams[type] {
                mutable.requestParams[type] = fallback
            }
            do {
                let updated = try await mutable.getChannelContentThrowing(forType: type, youtubeModel: client.model)
                primary = SecondaryFetchResult(videoTab: extractVideoTab(from: updated, type: type), source: updated, didFail: false)
            } catch {
                log.notice("fetchSecondaryTab(\(channelID, privacy: .public), \(String(describing: type), privacy: .public)) skipped: \(String(describing: error), privacy: .public)")
                primary = SecondaryFetchResult(videoTab: ChannelTab(items: [], continuationToken: nil), source: response, didFail: true)
            }
        }

        // YouTubeKit decodes empty lockup tabs; fall back for Videos/Live.
        if (type == .videos || type == .directs),
           primary.videoTab.items.isEmpty,
           let params = Self.fallbackTabParams[type] {
            let cacheKey = type == .directs ? directsFallbackCacheKey(channelID) : channelID
            let tabPath = type == .directs ? "streams" : "videos"
            log.notice("[channel] YouTubeKit returned 0 \(tabPath, privacy: .public) for \(channelID, privacy: .public); trying ChannelVideosFallbackService")
            do {
                let tab = try await videosFallback.fetchVideos(
                    channelID: channelID,
                    params: params,
                    cacheKey: cacheKey,
                    tabPath: tabPath
                )
                if !tab.items.isEmpty {
                    return SecondaryFetchResult(videoTab: tab, source: primary.source, didFail: false)
                }
            } catch {
                log.error("[channel] fallback fetch failed for \(channelID, privacy: .public): \(String(describing: error), privacy: .public)")
            }
        }
        return primary
    }

    /// Fixed tab `params`, as used by yt-dlp / Invidious.
    private static let fallbackTabParams: [ChannelInfosResponse.RequestTypes: String] = [
        .videos: "EgZ2aWRlb3PyBgQKAjoA",
        .shorts: "EgZzaG9ydHPyBgUKA5oBAA%3D%3D",
        .directs: "EgdzdHJlYW1z8gYECgJ6AA%3D%3D",
        .playlists: "EglwbGF5bGlzdHPyBgQKAkIA"
    ]

    /// Folds a tab's store and continuation into the primary response.
    private func merge(into target: inout ChannelInfosResponse, from source: ChannelInfosResponse) {
        for (key, value) in source.channelContentStore {
            target.channelContentStore[key] = value
        }
        for (key, value) in source.channelContentContinuationStore {
            target.channelContentContinuationStore[key] = value
        }
    }
}
