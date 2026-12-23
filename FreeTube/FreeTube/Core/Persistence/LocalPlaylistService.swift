import Foundation

@available(iOS 17.0, *)
nonisolated final class LocalPlaylistService: Sendable {
    private let writer: LocalPlaylistWriter
    private let remoteService: any PlaylistServicing
    private let videoService: any VideoServicing
    private let log = AppLog(subsystem: "com.leshko.freetube", category: "LocalPlaylists")

    init(
        writer: LocalPlaylistWriter = .shared,
        remoteService: any PlaylistServicing = PlaylistService(),
        videoService: any VideoServicing = VideoService()
    ) {
        self.writer = writer
        self.remoteService = remoteService
        self.videoService = videoService
    }

    func playlists() async -> [LocalPlaylistSnapshot] { await writer.playlists() }
    func playlistsMatchingVideo(query: String) async -> [String: String] {
        await writer.playlistsMatchingVideo(query: query)
    }
    func details(id: String) async -> LocalPlaylistDetails? { await writer.details(playlistID: id) }
    func create(title: String) async -> String { await writer.create(title: title) }
    func add(video: Video, to playlistID: String) async { await writer.add(video: video, to: playlistID) }
    func append(videos: [Video], to playlistID: String) async {
        await writer.append(videos: videos, to: playlistID)
    }
    /// Search results already carry display metadata, so save them without a second video request.
    func addSearchedVideo(_ video: Video, to playlistID: String) async throws {
        guard !(await writer.contains(videoID: video.id, playlistID: playlistID)) else {
            throw LocalPlaylistAddError.alreadySaved
        }
        try Task.checkCancellation()
        await writer.add(video: video, to: playlistID)
    }
    /// Resolve a single pasted link before saving; unlike a CSV import, this action should
    /// show an error for unavailable videos instead of leaving a placeholder in the list.
    func addVideo(from link: String, to playlistID: String) async throws {
        guard let id = YouTubeVideoLink.videoID(from: link, allowBareID: true) else {
            throw LocalPlaylistAddError.invalidVideoLink
        }
        guard !(await writer.contains(videoID: id, playlistID: playlistID)) else {
            throw LocalPlaylistAddError.alreadySaved
        }
        let placeholder = Video(
            id: id, title: id, channelID: "", channelName: "",
            channelThumbnailURL: nil,
            thumbnailURL: URL(string: "https://i.ytimg.com/vi/\(id)/hqdefault.jpg"),
            duration: nil, viewCount: nil, publishedAt: nil, descriptionSnippet: nil,
            isLive: false, isShort: false
        )
        let video: Video
        do {
            video = try await resolveImportedMetadata(for: placeholder)
        } catch LocalPlaylistImportError.noVideos {
            throw LocalPlaylistAddError.videoUnavailable
        }
        try Task.checkCancellation()
        await writer.add(video: video, to: playlistID)
    }
    func remove(videoID: String, from playlistID: String) async { await writer.remove(videoID: videoID, from: playlistID) }
    func remove(videoIDs: Set<String>, from playlistID: String) async {
        await writer.remove(videoIDs: videoIDs, from: playlistID)
    }
    func delete(id: String) async { await writer.delete(playlistID: id) }
    func delete(ids: Set<String>) async { await writer.deletePlaylists(ids) }
    func reorderPlaylists(_ orderedIDs: [String]) async { await writer.reorderPlaylists(orderedIDs) }
    func update(id: String, title: String, descriptionText: String?) async {
        await writer.updatePlaylist(playlistID: id, title: title, descriptionText: descriptionText)
    }
    func setArtwork(id: String, data: Data?) async {
        await writer.setArtwork(playlistID: id, data: data)
    }
    func contains(videoID: String, playlistID: String) async -> Bool {
        await writer.contains(videoID: videoID, playlistID: playlistID)
    }
    func isInPersonalPlaylist(videoID: String) async -> Bool {
        await writer.isInPersonalPlaylist(videoID: videoID)
    }
    func move(playlistID: String, from source: IndexSet, to destination: Int) async {
        await writer.moveVideos(playlistID: playlistID, from: source, to: destination)
    }
    func isRemoteSaved(id: String) async -> Bool { await writer.isRemotePlaylistSaved(id) }
    func removeRemotePlaylist(id: String) async { await writer.deleteRemotePlaylist(id) }
    func hasLocalCopy(sourcePlaylistID: String) async -> Bool {
        await writer.hasCopiedPlaylist(sourcePlaylistID: sourcePlaylistID)
    }
    func removeLocalCopies(sourcePlaylistID: String) async {
        await writer.removeCopiedPlaylists(sourcePlaylistID: sourcePlaylistID)
    }

    /// Saves every available page of a public YouTube playlist as a standalone local snapshot.
    func saveRemotePlaylist(_ playlist: Playlist) async throws {
        let pages = try await fetchAllPages(for: playlist)
        _ = await writer.replace(
            title: pages.title,
            descriptionText: pages.descriptionText,
            sourcePlaylistID: playlist.id,
            videos: pages.videos
        )
    }

    func saveIndependentCopy(of playlist: Playlist) async throws {
        let pages = try await fetchAllPages(for: playlist)
        _ = await writer.replace(
            title: pages.title,
            descriptionText: pages.descriptionText,
            sourcePlaylistID: nil,
            videos: pages.videos,
            copiedFromPlaylistID: playlist.id
        )
    }

    func saveLocalCopy(of snapshot: LocalPlaylistSnapshot) async throws {
        if snapshot.isReferenceOnly {
            guard let sourceID = snapshot.sourcePlaylistID else { return }
            let playlist = Playlist(
                id: sourceID,
                title: snapshot.title,
                channelID: nil,
                channelName: nil,
                thumbnailURL: snapshot.thumbnailURL,
                videoCount: snapshot.videoCount,
                descriptionText: snapshot.descriptionText,
                isOwnedByUser: false
            )
            try await saveIndependentCopy(of: playlist)
        } else {
            _ = await writer.duplicatePlaylist(
                playlistID: snapshot.id,
                title: snapshot.title,
                copiedFromPlaylistID: snapshot.sourcePlaylistID
            )
        }
    }

    func duplicatePlaylist(_ snapshot: LocalPlaylistSnapshot) async {
        _ = await writer.duplicatePlaylist(
            playlistID: snapshot.id,
            title: String(localized: "\(snapshot.title) Copy"),
            copiedFromPlaylistID: nil
        )
    }

    @discardableResult
    func saveReference(
        _ playlist: Playlist,
        thumbnailURL: URL?,
        videoCount: Int?
    ) async -> Bool {
        let id = await writer.saveReference(
            sourcePlaylistID: playlist.id,
            title: playlist.title,
            descriptionText: playlist.descriptionText,
            thumbnailURL: thumbnailURL ?? playlist.thumbnailURL,
            videoCount: videoCount ?? playlist.videoCount
        )
        return id != nil
    }

    private func fetchAllPages(for playlist: Playlist) async throws -> (
        title: String, descriptionText: String?, videos: [Video]
    ) {
        let details = try await remoteService.fetchPlaylist(id: playlist.id)
        var videos = details.videos
        var continuation = details.continuationToken
        var fetchedTokens = Set<String>()
        while let token = continuation, fetchedTokens.insert(token).inserted {
            try Task.checkCancellation()
            let page = try await remoteService.fetchMore(continuation: token)
            let known = Set(videos.map(\.id))
            videos.append(contentsOf: page.videos.filter { !known.contains($0.id) })
            continuation = page.continuationToken
        }
        let title = details.playlist.title.isEmpty ? playlist.title : details.playlist.title
        return (title, details.playlist.descriptionText, videos)
    }

    func restoreFromYouTube(sourcePlaylistID: String) async throws {
        let placeholder = Playlist(
            id: sourcePlaylistID, title: "", channelID: nil, channelName: nil,
            thumbnailURL: nil, videoCount: nil, descriptionText: nil, isOwnedByUser: false
        )
        try await saveRemotePlaylist(placeholder)
    }

    @discardableResult
    func importCSV(data: Data, filename: String) async throws -> String {
        guard var text = String(data: data, encoding: .utf8) else { throw LocalPlaylistImportError.invalidCSV }
        if text.first == "\u{feff}" { text.removeFirst() }
        let lines = text.components(separatedBy: .newlines).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        guard let header = lines.first else { throw LocalPlaylistImportError.invalidCSV }
        let columns = Self.csvFields(header).map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
        guard let idColumn = columns.firstIndex(of: "video id") else { throw LocalPlaylistImportError.invalidCSV }

        var seen = Set<String>()
        let videoIDs = lines.dropFirst().compactMap { line -> String? in
            let fields = Self.csvFields(line)
            guard fields.indices.contains(idColumn) else { return nil }
            let id = fields[idColumn].trimmingCharacters(in: .whitespacesAndNewlines)
            guard !id.isEmpty, seen.insert(id).inserted else { return nil }
            return id
        }
        guard !videoIDs.isEmpty else { throw LocalPlaylistImportError.noVideos }

        let rawName = URL(fileURLWithPath: filename).deletingPathExtension().lastPathComponent
        let title = rawName.hasSuffix("-videos") ? String(rawName.dropLast(7)) : rawName
        let videos = videoIDs.map { id in
            Video(
                id: id, title: id, channelID: "", channelName: "",
                channelThumbnailURL: nil,
                thumbnailURL: URL(string: "https://i.ytimg.com/vi/\(id)/hqdefault.jpg"),
                duration: nil, viewCount: nil, publishedAt: nil, descriptionSnippet: nil,
                isLive: false, isShort: false
            )
        }
        log.info("CSV staged playlist=\(title, privacy: .public) videos=\(videos.count, privacy: .public)")
        return await writer.replace(
            title: title.isEmpty ? "Imported playlist" : title,
            sourcePlaylistID: nil,
            videos: videos,
            requiresMetadataHydration: true
        )
    }

    func prepareLegacyImports() async { await writer.prepareLegacyImportedMetadata() }

    func playlistsAwaitingMetadata() async -> [LocalPlaylistSnapshot] {
        await writer.playlists().filter(\.isHydratingMetadata)
    }

    func scheduleMetadataRefresh(id playlistID: String) async -> Bool {
        await writer.scheduleMetadataRefresh(playlistID: playlistID)
    }

    func playlistsAwaitingMetadataRefresh() async -> [String] {
        await writer.playlistsAwaitingMetadataRefresh()
    }

    /// Walks only the persisted remainder. Network failures leave each video's saved metadata
    /// intact and advance the checkpoint so one unavailable item never stalls a large playlist.
    func refreshPendingMetadata(id playlistID: String) async {
        while !Task.isCancelled {
            guard let saved = await writer.nextMetadataRefreshVideo(playlistID: playlistID) else { break }
            let refreshed = await refreshedMetadata(for: saved)
            guard !Task.isCancelled else { return }
            await writer.completeMetadataRefresh(
                videoID: saved.id, playlistID: playlistID, refreshed: refreshed
            )
            try? await Task.sleep(for: .milliseconds(200))
        }
    }

    private func refreshedMetadata(for saved: Video) async -> Video? {
        let playerInfo: VideoInfo?
        do {
            playerInfo = try await videoService.fetchInfo(id: saved.id)
        } catch {
            guard !Task.isCancelled else { return nil }
            log.notice("Playlist player metadata unavailable for \(saved.id, privacy: .public): \(String(describing: error), privacy: .public)")
            playerInfo = nil
        }
        guard !Task.isCancelled else { return nil }
        let watchInfo: VideoInfo?
        do {
            watchInfo = try await videoService.fetchMoreInfo(id: saved.id)
        } catch {
            guard !Task.isCancelled else { return nil }
            log.notice("Playlist watch metadata unavailable for \(saved.id, privacy: .public): \(String(describing: error), privacy: .public)")
            watchInfo = nil
        }
        guard !Task.isCancelled, playerInfo != nil || watchInfo != nil else { return nil }
        let resolvedDuration = playerInfo?.video.duration ?? saved.duration
        log.info("Playlist refreshed video=\(saved.id, privacy: .public) duration=\(resolvedDuration ?? 0, privacy: .public)s")
        let title = [watchInfo?.video.title, playerInfo?.video.title]
            .compactMap { $0 }.first(where: { !$0.isEmpty }) ?? saved.title
        let channelName = [watchInfo?.video.channelName, playerInfo?.video.channelName]
            .compactMap { $0 }.first(where: { !$0.isEmpty }) ?? saved.channelName
        let channelID = [watchInfo?.video.channelID, playerInfo?.video.channelID]
            .compactMap { $0 }.first(where: { !$0.isEmpty }) ?? saved.channelID
        return Video(
            id: saved.id,
            title: title,
            channelID: channelID,
            channelName: channelName,
            channelThumbnailURL: watchInfo?.video.channelThumbnailURL
                ?? playerInfo?.video.channelThumbnailURL ?? saved.channelThumbnailURL,
            thumbnailURL: playerInfo?.video.thumbnailURL
                ?? watchInfo?.video.thumbnailURL ?? saved.thumbnailURL,
            duration: resolvedDuration,
            viewCount: playerInfo?.video.viewCount ?? saved.viewCount,
            publishedAt: playerInfo?.video.publishedAt ?? saved.publishedAt,
            publishedRelative: watchInfo?.uploadDateText
                ?? playerInfo?.video.publishedRelative ?? saved.publishedRelative,
            descriptionSnippet: watchInfo?.descriptionText
                ?? playerInfo?.descriptionText ?? saved.descriptionSnippet,
            isLive: playerInfo?.video.isLive ?? saved.isLive,
            // Neither detail response classifies Shorts; keep the saved classification.
            isShort: saved.isShort
        )
    }

    func hydratePendingPlaylist(id playlistID: String) async {
        let candidates = await writer.pendingMetadataVideos(playlistID: playlistID)
        log.info("Metadata hydration started playlist=\(playlistID, privacy: .public) remaining=\(candidates.count, privacy: .public)")
        var failures = 0
        for (index, placeholder) in candidates.enumerated() {
            guard !Task.isCancelled else {
                await writer.notifyMetadataProgress()
                return
            }
            let resolved: Video?
            do {
                resolved = try await resolveImportedMetadata(for: placeholder)
            } catch {
                resolved = nil
                failures += 1
                log.error("Metadata hydration failed video=\(placeholder.id, privacy: .public): \(String(describing: error), privacy: .public)")
            }
            let shouldPublishProgress = (index + 1).isMultiple(of: 5) || index == candidates.count - 1
            await writer.applyHydrationResult(
                video: resolved,
                videoID: placeholder.id,
                playlistID: playlistID,
                notifyProgress: shouldPublishProgress
            )
            try? await Task.sleep(for: .milliseconds(200))
        }
        log.info("Metadata hydration finished playlist=\(playlistID, privacy: .public) processed=\(candidates.count, privacy: .public) failures=\(failures, privacy: .public)")
    }

    /// The player-info endpoint can reject a video even when its watch metadata remains public.
    /// Try it first because it provides richer counts, then independently fall back to the watch
    /// metadata response rather than marking the imported ID unavailable.
    private func resolveImportedMetadata(for placeholder: Video) async throws -> Video {
        do {
            let info = try await videoService.fetchInfo(id: placeholder.id)
            guard !info.video.title.isEmpty else { throw LocalPlaylistImportError.noVideos }
            return importedVideo(from: info, placeholder: placeholder)
        } catch {
            log.notice("Player metadata unavailable for \(placeholder.id, privacy: .public); trying watch metadata")
            let info = try await videoService.fetchMoreInfo(id: placeholder.id)
            guard !info.video.title.isEmpty else { throw LocalPlaylistImportError.noVideos }
            return importedVideo(from: info, placeholder: placeholder)
        }
    }

    private func importedVideo(from info: VideoInfo, placeholder: Video) -> Video {
        let video = info.video
        return Video(
            id: placeholder.id,
            title: video.title.isEmpty ? placeholder.id : video.title,
            channelID: video.channelID,
            channelName: video.channelName,
            channelThumbnailURL: video.channelThumbnailURL,
            thumbnailURL: placeholder.thumbnailURL,
            duration: video.duration ?? placeholder.duration,
            viewCount: video.viewCount ?? placeholder.viewCount,
            publishedAt: video.publishedAt ?? placeholder.publishedAt,
            publishedRelative: info.uploadDateText ?? video.publishedRelative,
            descriptionSnippet: info.descriptionText ?? video.descriptionSnippet,
            isLive: video.isLive,
            isShort: video.isShort
        )
    }

    func retryFailedMetadata(id playlistID: String) async {
        await writer.retryFailedMetadata(playlistID: playlistID)
    }

    private static func csvFields(_ line: String) -> [String] {
        var fields = [String]()
        var field = ""
        var quoted = false
        var index = line.startIndex
        while index < line.endIndex {
            let character = line[index]
            if character == "\"" {
                let next = line.index(after: index)
                if quoted, next < line.endIndex, line[next] == "\"" {
                    field.append("\"")
                    index = next
                } else { quoted.toggle() }
            } else if character == ",", !quoted {
                fields.append(field); field = ""
            } else { field.append(character) }
            index = line.index(after: index)
        }
        fields.append(field)
        return fields
    }
}
