import Foundation

/// Decodes `videoRenderer` / `lockupViewModel` items from anonymous InnerTube responses.
nonisolated enum ChannelVideoJSONDecoder {
    static func video(fromRenderer json: [String: Any], channelID: String) -> Video? {
        guard let videoID = json["videoId"] as? String else { return nil }
        if hasMembersOnlyBadge(json["badges"]) { return nil }

        let title: String = {
            if let simple = (json["title"] as? [String: Any])?["simpleText"] as? String { return simple }
            let runs = (json["title"] as? [String: Any])?["runs"] as? [[String: Any]] ?? []
            return runs.compactMap { $0["text"] as? String }.joined()
        }()

        let ownerRun = ((json["ownerText"] as? [String: Any])?["runs"] as? [[String: Any]])?.first
            ?? ((json["longBylineText"] as? [String: Any])?["runs"] as? [[String: Any]])?.first
            ?? ((json["shortBylineText"] as? [String: Any])?["runs"] as? [[String: Any]])?.first
        let channelName = ownerRun?["text"] as? String ?? ""
        let resolvedChannelID = (((ownerRun?["navigationEndpoint"] as? [String: Any])?["browseEndpoint"] as? [String: Any])?["browseId"] as? String) ?? channelID

        let thumb = ((json["thumbnail"] as? [String: Any])?["thumbnails"] as? [[String: Any]])?
            .compactMap { $0["url"] as? String }.last.flatMap(URL.init(string:))
            ?? Mappers.canonicalThumbnailURL(for: videoID)

        let durationText = (json["lengthText"] as? [String: Any])?["simpleText"] as? String
        let viewText = (json["shortViewCountText"] as? [String: Any])?["simpleText"] as? String
            ?? ((json["shortViewCountText"] as? [String: Any])?["runs"] as? [[String: Any]])?
                .compactMap { $0["text"] as? String }.joined()
        if let viewText, Mappers.looksLikeRelativeAge(viewText) { return nil }
        let publishedRel = (json["publishedTimeText"] as? [String: Any])?["simpleText"] as? String

        return Video(
            id: videoID,
            title: title,
            channelID: resolvedChannelID,
            channelName: channelName,
            channelThumbnailURL: nil,
            thumbnailURL: thumb,
            duration: parseDuration(durationText),
            viewCount: Mappers.parseAbbreviatedCount(viewText),
            publishedAt: nil,
            publishedRelative: publishedRel,
            descriptionSnippet: nil,
            isLive: durationText == nil,
            isShort: false
        )
    }

    static func video(fromLockup json: [String: Any], channelID: String) -> Video? {
        guard
            let videoID = json["contentId"] as? String,
            (json["contentType"] as? String) == "LOCKUP_CONTENT_TYPE_VIDEO"
        else { return nil }

        let lockupMeta = (json["metadata"] as? [String: Any])?["lockupMetadataViewModel"] as? [String: Any]
        let title = ((lockupMeta?["title"] as? [String: Any])?["content"] as? String) ?? ""

        let rows = ((lockupMeta?["metadata"] as? [String: Any])?["contentMetadataViewModel"] as? [String: Any])?["metadataRows"] as? [[String: Any]]
        var channelName = ""
        var viewsText: String?
        var publishedRel: String?
        for row in rows ?? [] {
            if hasMembersOnlyLockupBadge(row["badges"]) { return nil }
            guard let parts = row["metadataParts"] as? [[String: Any]] else { continue }
            for part in parts {
                guard let textJSON = part["text"] as? [String: Any],
                      let content = textJSON["content"] as? String else { continue }
                let commandRuns = textJSON["commandRuns"] as? [[String: Any]]
                let webType = ((((commandRuns?.first?["onTap"] as? [String: Any])?["innertubeCommand"] as? [String: Any])?["commandMetadata"] as? [String: Any])?["webCommandMetadata"] as? [String: Any])?["webPageType"] as? String
                if webType == "WEB_PAGE_TYPE_CHANNEL" {
                    channelName = content
                } else if viewsText == nil {
                    viewsText = content
                } else {
                    publishedRel = content
                }
            }
        }
        if let viewsText, Mappers.looksLikeRelativeAge(viewsText) { return nil }

        let sources = (((json["contentImage"] as? [String: Any])?["thumbnailViewModel"] as? [String: Any])?["image"] as? [String: Any])?["sources"] as? [[String: Any]]
        let thumb = sources?.compactMap { $0["url"] as? String }.last.flatMap(URL.init(string:))
            ?? Mappers.canonicalThumbnailURL(for: videoID)

        let overlays = ((json["contentImage"] as? [String: Any])?["thumbnailViewModel"] as? [String: Any])?["overlays"] as? [[String: Any]]
        let durationText: String? = {
            for overlay in overlays ?? [] {
                if let badges = (overlay["thumbnailOverlayBadgeViewModel"] as? [String: Any])?["thumbnailBadges"] as? [[String: Any]],
                   let text = (badges.first?["thumbnailBadgeViewModel"] as? [String: Any])?["text"] as? String {
                    return text
                }
                if let badges = (overlay["thumbnailBottomOverlayViewModel"] as? [String: Any])?["badges"] as? [[String: Any]],
                   let text = (badges.first?["thumbnailBadgeViewModel"] as? [String: Any])?["text"] as? String {
                    return text
                }
            }
            return nil
        }()

        return Video(
            id: videoID,
            title: title,
            channelID: channelID,
            channelName: channelName,
            channelThumbnailURL: nil,
            thumbnailURL: thumb,
            duration: parseDuration(durationText),
            viewCount: Mappers.parseAbbreviatedCount(viewsText),
            publishedAt: nil,
            publishedRelative: publishedRel,
            descriptionSnippet: nil,
            isLive: durationText == nil,
            isShort: false
        )
    }

    private static func hasMembersOnlyBadge(_ badges: Any?) -> Bool {
        guard let badges = badges as? [[String: Any]] else { return false }
        return badges.contains {
            ($0["metadataBadgeRenderer"] as? [String: Any])?["style"] as? String
                == "BADGE_STYLE_TYPE_MEMBERS_ONLY"
        }
    }

    private static func hasMembersOnlyLockupBadge(_ badges: Any?) -> Bool {
        guard let badges = badges as? [[String: Any]] else { return false }
        return badges.contains {
            ($0["badgeViewModel"] as? [String: Any])?["badgeStyle"] as? String
                == "BADGE_MEMBERS_ONLY"
        }
    }

    private static func parseDuration(_ text: String?) -> TimeInterval? {
        guard let text, text != "live" else { return nil }
        let parts = text.split(separator: ":").compactMap { Int($0) }
        guard !parts.isEmpty else { return nil }
        var seconds = 0
        for part in parts { seconds = seconds * 60 + part }
        return TimeInterval(seconds)
    }
}
