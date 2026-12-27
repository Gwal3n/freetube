import Foundation
import OSLog
import YouTubeKit

/// Search page with hits kept in YouTube relevance order (videos, channels, and playlists mixed).
struct SearchResult: Sendable {
    let items: [SearchHit]
    let continuationToken: String?

    var videos: [Video] {
        items.compactMap {
            if case .video(let video) = $0 { return video }
            return nil
        }
    }

    var channels: [Channel] {
        items.compactMap {
            if case .channel(let channel) = $0 { return channel }
            return nil
        }
    }

    var playlists: [Playlist] {
        items.compactMap {
            if case .playlist(let playlist) = $0 { return playlist }
            return nil
        }
    }

    init(items: [SearchHit], continuationToken: String?) {
        self.items = items
        self.continuationToken = continuationToken
    }
}

protocol SearchServicing: Sendable {
    func search(query: String, params: String?) async throws -> SearchResult
    func fetchMore(continuation: String) async throws -> SearchResult
    func autocomplete(query: String) async throws -> [SearchSuggestion]
}

extension SearchServicing {
    func search(query: String) async throws -> SearchResult {
        try await search(query: query, params: nil)
    }
}

/// Wraps `SearchResponse` (+Continuation) and `AutoCompletionResponse`.
final class SearchService: SearchServicing, ChannelSearchServicing {
    private let client: YouTubeKitClient
    private let browseSession: URLSession
    private let log = AppLog(subsystem: "com.leshko.freetube", category: "SearchService")

    nonisolated init(client: YouTubeKitClient = .shared, browseSession: URLSession? = nil) {
        self.client = client
        self.browseSession = browseSession ?? AnonymousURLSession.make()
    }

    func search(query: String, params: String? = nil) async throws -> SearchResult {
        let trimmedParams = params?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedParams = (trimmedParams?.isEmpty == false) ? trimmedParams : nil
        log.info(
            "Search query=\(query, privacy: .public) params=\(resolvedParams != nil ? "yes" : "no", privacy: .public)"
        )

        var data: YouTubeResponse.RequestData = [.query: query]
        if let resolvedParams {
            data[.params] = resolvedParams
            // Stock YouTubeKit search bodies have no `params` slot. Temporarily install the same
            // shape as restricted search so filter tokens can be omitted entirely when inactive.
            let previousHeaders = client.model.customHeaders[.search]
            client.model.customHeaders[.search] = Self.searchHeadersWithParams()
            defer { client.model.customHeaders[.search] = previousHeaders }
            do {
                let response = try await AppSearchResponse.sendThrowingRequest(
                    youtubeModel: client.model,
                    data: data
                )
                return mapResults(response.results, continuation: response.continuationToken)
            } catch {
                throw YouTubeServiceError.network(error)
            }
        }

        do {
            let response = try await AppSearchResponse.sendThrowingRequest(
                youtubeModel: client.model,
                data: data
            )
            return mapResults(response.results, continuation: response.continuationToken)
        } catch {
            throw YouTubeServiceError.network(error)
        }
    }

    func fetchMore(continuation: String) async throws -> SearchResult {
        do {
            let response = try await AppSearchContinuationResponse.sendThrowingRequest(
                youtubeModel: client.model,
                data: [.continuation: continuation]
            )
            return mapResults(response.results, continuation: response.continuationToken)
        } catch {
            throw YouTubeServiceError.network(error)
        }
    }

    func autocomplete(query: String) async throws -> [SearchSuggestion] {
        do {
            let response = try await AutoCompletionResponse.sendThrowingRequest(
                youtubeModel: client.model,
                data: [.query: query]
            )
            return response.autoCompletionEntries.map { SearchSuggestion(text: $0) }
        } catch {
            throw YouTubeServiceError.network(error)
        }
    }

    // MARK: - Channel search

    func searchChannel(channelID: String, query: String) async throws -> SearchResult {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return SearchResult(items: [], continuationToken: nil) }
        let payload: [String: Any] = [
            "context": Self.browseContext(),
            "browseId": channelID,
            "params": SearchParamsEncoder.channelSearchParams,
            "query": trimmed
        ]
        var page = try await sendChannelBrowse(payload: payload, channelID: channelID, kind: "initial")
        if page.videos.isEmpty, let reloadToken = page.reloadToken {
            let continuationPayload: [String: Any] = [
                "context": Self.browseContext(),
                "continuation": reloadToken
            ]
            page = try await sendChannelBrowse(payload: continuationPayload, channelID: channelID, kind: "reload")
        }
        log.info(
            "Channel search \(channelID, privacy: .public) results=\(page.videos.count, privacy: .public) continuation=\(page.continuation != nil, privacy: .public)"
        )
        return SearchResult(
            items: page.videos.map { .video($0) },
            continuationToken: page.continuation
        )
    }

    func fetchMoreChannelSearch(channelID: String, continuation: String) async throws -> SearchResult {
        let payload: [String: Any] = [
            "context": Self.browseContext(),
            "continuation": continuation
        ]
        let page = try await sendChannelBrowse(payload: payload, channelID: channelID, kind: "continuation")
        log.info(
            "Channel search continuation \(channelID, privacy: .public) results=\(page.videos.count, privacy: .public) continuation=\(page.continuation != nil, privacy: .public)"
        )
        return SearchResult(
            items: page.videos.map { .video($0) },
            continuationToken: page.continuation
        )
    }

    private func sendChannelBrowse(
        payload: [String: Any],
        channelID: String,
        kind: String
    ) async throws -> ChannelSearchPage {
        guard let url = URL(string: "https://www.youtube.com/youtubei/v1/browse?prettyPrint=false") else {
            throw YouTubeServiceError.network(NSError(domain: "SearchService", code: -1))
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("*/*", forHTTPHeaderField: "Accept")
        request.setValue("https://www.youtube.com", forHTTPHeaderField: "Origin")
        request.setValue("https://www.youtube.com/", forHTTPHeaderField: "Referer")
        request.setValue(
            "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/16.2 Safari/605.1.15",
            forHTTPHeaderField: "User-Agent"
        )
        do {
            request.httpBody = try JSONSerialization.data(withJSONObject: payload)
        } catch {
            throw YouTubeServiceError.decoding(error)
        }

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await browseSession.data(for: request)
        } catch {
            throw YouTubeServiceError.network(error)
        }
        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            throw YouTubeServiceError.network(NSError(domain: "SearchService", code: http.statusCode))
        }
        let root: Any
        do {
            root = try JSONSerialization.jsonObject(with: data)
        } catch {
            throw YouTubeServiceError.decoding(error)
        }
        return ChannelSearchPageDecoder.decode(root: root, channelID: channelID)
    }

    private static func browseContext() -> [String: Any] {
        [
            "client": [
                "hl": "en",
                "gl": "US",
                "clientName": "WEB",
                "clientVersion": "2.20260213.01.00",
                "deviceMake": "Apple",
                "userAgent": "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/16.2 Safari/605.1.15,gzip(gfe)",
                "osName": "Macintosh",
                "osVersion": "10_15_7",
                "platform": "DESKTOP",
                "clientFormFactor": "UNKNOWN_INPUT_FORM_FACTOR",
                "browserName": "Safari",
                "browserVersion": "16.2"
            ],
            "user": ["lockedSafetyMode": false],
            "request": ["useSsl": true]
        ]
    }

    private func mapResults(_ results: [any YTSearchResult], continuation: String?) -> SearchResult {
        let items: [SearchHit] = results.compactMap { result in
            if let yt = result as? YTVideo, let video = Mappers.video(from: yt) {
                return .video(video)
            }
            if let yt = result as? YTChannel {
                return .channel(Mappers.channel(from: yt))
            }
            if let yt = result as? YTPlaylist {
                // Mixes are generated per viewer by the watch page; the anonymous playlist
                // browse request returns them empty, so a Mix result could only open blank.
                let playlist = Mappers.playlist(from: yt)
                return playlist.isMix ? nil : .playlist(playlist)
            }
            return nil
        }
        return SearchResult(items: items, continuationToken: continuation)
    }

    /// YouTubeKit's default search body has no `params` field. This mirrors that body and inserts
    /// the same params slot restricted-search already uses.
    private static func searchHeadersWithParams() -> HeadersList {
        let model = YouTubeKitClient.shared.model
        let language = model.selectedLocaleLanguageCode
        let country = model.selectedLocaleCountryCode.uppercased()
        let locale = model.selectedLocale
        return HeadersList(
            url: URL(string: "https://www.youtube.com/youtubei/v1/search")!,
            method: .POST,
            headers: [
                .init(name: "Accept", content: "*/*"),
                .init(name: "Accept-Encoding", content: "gzip, deflate, br"),
                .init(name: "Host", content: "www.youtube.com"),
                .init(name: "User-Agent", content: "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/16.2 Safari/605.1.15"),
                .init(name: "Accept-Language", content: "\(locale);q=0.9"),
                .init(name: "Origin", content: "https://www.youtube.com/"),
                .init(name: "Referer", content: "https://www.youtube.com/"),
                .init(name: "Connection", content: "keep-alive"),
                .init(name: "Content-Type", content: "application/json"),
                .init(name: "X-Youtube-Client-Name", content: "1"),
                .init(name: "Priority", content: "u=3, i"),
                .init(name: "X-Origin", content: "https://www.youtube.com")
            ],
            addQueryAfterParts: [
                .init(index: 0, encode: true, content: .query),
                .init(index: 1, encode: false, content: .query),
                .init(index: 2, encode: false, content: .params, optional: false)
            ],
            httpBody: [
                "{\"context\":{\"client\":{\"hl\":\"\(language)\",\"gl\":\"\(country)\",\"userAgent\":\"Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/16.2 Safari/605.1.15,gzip(gfe)\",\"clientName\":\"WEB\",\"clientVersion\":\"2.20260213.01.00\",\"osName\":\"Macintosh\",\"osVersion\":\"10_15_7\",\"timeZone\":\"Europe/Zurich\",\"browserName\":\"Safari\",\"browserVersion\":\"16.2\",\"utcOffsetMinutes\":60,\"mainAppWebInfo\":{\"graftUrl\":\"/results?search_query=",
                "\"}},\"user\":{\"lockedSafetyMode\":false},\"request\":{\"useSsl\":true,\"internalExperimentFlags\":[],\"consistencyTokenJars\":[]}},\"query\":\"",
                "\", \"params\": \"",
                "\"}"
            ],
            parameters: [
                .init(name: "prettyPrint", content: "false")
            ]
        )
    }
}

/// Search decoder that supplements YouTubeKit's legacy renderer handling with the modern
/// `lockupViewModel` shape now used for playlist results.
private struct AppSearchResponse: YouTubeResponse {
    static let headersType: HeaderTypes = .search
    static let parametersValidationList: ValidationList = [.query: .existenceValidator]
    var results: [any YTSearchResult] = []
    var continuationToken: String?

    static func decodeJSON(json: JSON) -> Self {
        let sections = json["contents", "twoColumnSearchResultsRenderer", "primaryContents", "sectionListRenderer", "contents"].arrayValue
        return SearchResponseDecoder.decodeSections(sections)
    }
}

private struct AppSearchContinuationResponse: ResponseContinuation {
    static let headersType: HeaderTypes = .searchContinuationHeaders
    static let parametersValidationList: ValidationList = [.continuation: .existenceValidator]
    var continuationToken: String?
    var results: [any YTSearchResult] = []

    static func decodeJSON(json: JSON) -> Self {
        let commands = json["onResponseReceivedCommands"].arrayValue
            + json["onResponseReceivedEndpoints"].arrayValue
        let sections = commands.flatMap {
            $0["appendContinuationItemsAction", "continuationItems"].arrayValue
        }
        let decoded = SearchResponseDecoder.decodeSections(sections)
        return Self(continuationToken: decoded.continuationToken, results: decoded.results)
    }
}

private enum SearchResponseDecoder {
    static func decodeSections(_ sections: [JSON]) -> AppSearchResponse {
        var response = AppSearchResponse()
        for section in sections {
            if let token = section["continuationItemRenderer", "continuationEndpoint", "continuationCommand", "token"].string {
                response.continuationToken = token
                continue
            }
            let items = section["itemSectionRenderer", "contents"].array
                ?? section["shelfRenderer", "content", "verticalListRenderer", "items"].array
                ?? [section]
            if let token = items.compactMap({
                $0["continuationItemRenderer", "continuationEndpoint", "continuationCommand", "token"].string
            }).first {
                response.continuationToken = token
            }
            response.results.append(contentsOf: decodeItems(items))
        }
        return response
    }

    private static func decodeItems(_ items: [JSON]) -> [any YTSearchResult] {
        items.flatMap { item -> [any YTSearchResult] in
            if let video = YTVideo.decodeJSON(json: item["videoRenderer"]) { return [video] }
            if let channel = YTChannel.decodeJSON(json: item["channelRenderer"]) { return [channel] }
            if let playlist = YTPlaylist.decodeJSON(json: item["playlistRenderer"]) { return [playlist] }
            let lockup = item["lockupViewModel"]
            if let playlist = YTPlaylist.decodeLockupJSON(json: lockup) { return [playlist] }
            if let video = YTVideo.decodeLockupJSON(json: lockup) { return [video] }
            if item["richItemRenderer", "content"].exists() {
                return decodeItems([item["richItemRenderer", "content"]])
            }
            if let nested = item["shelfRenderer", "content", "verticalListRenderer", "items"].array {
                return decodeItems(nested)
            }
            return []
        }
    }
}



private struct ChannelSearchPage {
    let videos: [Video]
    let continuation: String?
    let reloadToken: String?
}

private enum ChannelSearchPageDecoder {
    static func decode(root: Any, channelID: String) -> ChannelSearchPage {
        guard let dictionary = root as? [String: Any] else {
            return ChannelSearchPage(videos: [], continuation: nil, reloadToken: nil)
        }
        var videos: [Video] = []
        var continuation: String?
        var reloadToken: String?

        if let contents = dictionary["continuationContents"] as? [String: Any],
           let sectionList = contents["sectionListContinuation"] as? [String: Any] {
            decodeSectionList(
                sectionList,
                videos: &videos,
                continuation: &continuation,
                reloadToken: &reloadToken,
                channelID: channelID
            )
            return ChannelSearchPage(videos: videos, continuation: continuation, reloadToken: reloadToken)
        }

        if let actions = dictionary["onResponseReceivedActions"] as? [[String: Any]] {
            for action in actions {
                let container = (action["appendContinuationItemsAction"] as? [String: Any])
                    ?? (action["reloadContinuationItemsCommand"] as? [String: Any])
                guard let items = container?["continuationItems"] as? [[String: Any]] else { continue }
                decodeItems(items, videos: &videos, continuation: &continuation, channelID: channelID)
            }
            if !videos.isEmpty || continuation != nil {
                return ChannelSearchPage(videos: videos, continuation: continuation, reloadToken: nil)
            }
        }

        guard let contents = dictionary["contents"] as? [String: Any] else {
            return ChannelSearchPage(videos: [], continuation: nil, reloadToken: nil)
        }

        if let twoColumn = contents["twoColumnBrowseResultsRenderer"] as? [String: Any],
           let tabs = twoColumn["tabs"] as? [[String: Any]] {
            for tab in tabs {
                if let expandable = tab["expandableTabRenderer"] as? [String: Any],
                   let content = expandable["content"] as? [String: Any],
                   let sectionList = content["sectionListRenderer"] as? [String: Any] {
                    decodeSectionList(
                        sectionList,
                        videos: &videos,
                        continuation: &continuation,
                        reloadToken: &reloadToken,
                        channelID: channelID
                    )
                }
                if videos.isEmpty,
                   let renderer = tab["tabRenderer"] as? [String: Any],
                   renderer["selected"] as? Bool == true,
                   let content = renderer["content"] as? [String: Any],
                   let sectionList = content["sectionListRenderer"] as? [String: Any] {
                    decodeSectionList(
                        sectionList,
                        videos: &videos,
                        continuation: &continuation,
                        reloadToken: &reloadToken,
                        channelID: channelID
                    )
                }
            }
        }

        if videos.isEmpty,
           let singleColumn = contents["singleColumnBrowseResultsRenderer"] as? [String: Any],
           let tabs = singleColumn["tabs"] as? [[String: Any]] {
            for tab in tabs {
                if let renderer = tab["tabRenderer"] as? [String: Any],
                   let content = renderer["content"] as? [String: Any],
                   let sectionList = content["sectionListRenderer"] as? [String: Any] {
                    decodeSectionList(
                        sectionList,
                        videos: &videos,
                        continuation: &continuation,
                        reloadToken: &reloadToken,
                        channelID: channelID
                    )
                }
            }
        }

        return ChannelSearchPage(videos: videos, continuation: continuation, reloadToken: reloadToken)
    }

    private static func decodeSectionList(
        _ sectionList: [String: Any],
        videos: inout [Video],
        continuation: inout String?,
        reloadToken: inout String?,
        channelID: String
    ) {
        if let token = reloadContinuationToken(in: sectionList["continuations"]) {
            reloadToken = token
        }
        if let token = continuationToken(in: sectionList["continuations"]) {
            continuation = token
        }
        guard let sections = sectionList["contents"] as? [[String: Any]] else { return }
        decodeItems(sections, videos: &videos, continuation: &continuation, channelID: channelID)
    }

    private static func decodeItems(
        _ items: [[String: Any]],
        videos: inout [Video],
        continuation: inout String?,
        channelID: String
    ) {
        for item in items {
            if let token = itemContinuationToken(item) {
                continuation = token
                continue
            }
            if let video = item["videoRenderer"] as? [String: Any],
               let decoded = ChannelVideoJSONDecoder.video(fromRenderer: video, channelID: channelID) {
                videos.append(decoded)
                continue
            }
            if let lockup = item["lockupViewModel"] as? [String: Any],
               let decoded = ChannelVideoJSONDecoder.video(fromLockup: lockup, channelID: channelID) {
                videos.append(decoded)
                continue
            }
            if let section = item["itemSectionRenderer"] as? [String: Any] {
                if let token = continuationToken(in: section["continuations"]) {
                    continuation = token
                }
                if let nested = section["contents"] as? [[String: Any]] {
                    decodeItems(nested, videos: &videos, continuation: &continuation, channelID: channelID)
                }
                continue
            }
            if let rich = (item["richItemRenderer"] as? [String: Any])?["content"] as? [String: Any] {
                decodeItems([rich], videos: &videos, continuation: &continuation, channelID: channelID)
                continue
            }
            if let shelf = ((item["shelfRenderer"] as? [String: Any])?["content"] as? [String: Any])?["verticalListRenderer"] as? [String: Any],
               let nested = shelf["items"] as? [[String: Any]] {
                decodeItems(nested, videos: &videos, continuation: &continuation, channelID: channelID)
            }
        }
    }

    private static func itemContinuationToken(_ item: [String: Any]) -> String? {
        guard let renderer = item["continuationItemRenderer"] as? [String: Any] else { return nil }
        if let endpoint = renderer["continuationEndpoint"] as? [String: Any],
           let command = endpoint["continuationCommand"] as? [String: Any],
           let token = command["token"] as? String {
            return token
        }
        if let button = (renderer["button"] as? [String: Any])?["buttonRenderer"] as? [String: Any],
           let command = button["command"] as? [String: Any],
           let continuationCommand = command["continuationCommand"] as? [String: Any],
           let token = continuationCommand["token"] as? String {
            return token
        }
        return nil
    }

    private static func continuationToken(in value: Any?) -> String? {
        guard let entries = value as? [[String: Any]] else { return nil }
        for entry in entries {
            if let token = (entry["nextContinuationData"] as? [String: Any])?["continuation"] as? String {
                return token
            }
            if let token = (entry["continuationCommand"] as? [String: Any])?["token"] as? String {
                return token
            }
        }
        return nil
    }

    private static func reloadContinuationToken(in value: Any?) -> String? {
        guard let entries = value as? [[String: Any]] else { return nil }
        for entry in entries {
            if let token = (entry["reloadContinuationData"] as? [String: Any])?["continuation"] as? String {
                return token
            }
        }
        return nil
    }
}
