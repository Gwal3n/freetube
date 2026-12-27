import Foundation
import OSLog

/// Channel Videos/Live fallback when YouTubeKit misses `lockupViewModel` tab items.
@available(iOS 17.0, *)
nonisolated final class ChannelVideosFallbackService: Sendable {
    private let session: URLSession
    private let client: YouTubeKitClient
    private let state = State()
    private let log = AppLog(subsystem: "com.leshko.freetube", category: "ChannelVideosFallback")

    init(client: YouTubeKitClient = .shared, session: URLSession? = nil) {
        self.client = client
        self.session = session ?? AnonymousURLSession.make()
    }

    private actor State {
        private var continuations: [String: String] = [:]
        func get(_ key: String) -> String? { continuations[key] }
        func set(_ key: String, token: String?) {
            if let token, !token.isEmpty {
                continuations[key] = token
            } else {
                continuations.removeValue(forKey: key)
            }
        }
        func contains(_ key: String) -> Bool { continuations[key] != nil }
    }

    func hasPendingContinuation(channelID: String, cacheKey: String? = nil) async -> Bool {
        await state.contains(cacheKey ?? channelID)
    }

    func fetchVideos(
        channelID: String,
        params: String,
        cacheKey: String? = nil,
        sort: ChannelVideoSort = .newest,
        tabPath: String = "videos"
    ) async throws -> ChannelTab<Video> {
        if sort != .newest {
            let discovery = try await sendBrowse(
                body: Self.initialBrowseBody(channelID: channelID, params: ChannelVideoSort.newest.requestParameters),
                channelID: channelID,
                kind: "sort-discovery"
            ) { root in
                ([], Self.decodeSortToken(root: root, sort: sort))
            }
            guard let sortToken = discovery.continuation else {
                throw YouTubeServiceError.decoding(NSError(
                    domain: "ChannelVideosFallback",
                    code: -4,
                    userInfo: [NSLocalizedDescriptionKey: "YouTube did not provide the requested channel sort."]
                ))
            }
            let result = try await sendBrowse(
                body: Self.continuationBody(token: sortToken),
                channelID: channelID,
                kind: "sort-\(sort.rawValue)"
            ) { root in
                Self.decodeContinuation(root: root, channelID: channelID)
            }
            await state.set(cacheKey ?? channelID, token: result.continuation)
            return ChannelTab(items: result.videos, continuationToken: result.continuation)
        }

        let body = Self.initialBrowseBody(channelID: channelID, params: params)
        let result = try await sendBrowse(body: body, channelID: channelID, kind: "initial-\(tabPath)") { root in
            Self.decodeVideosTab(root: root, channelID: channelID, tabPath: tabPath)
        }
        await state.set(cacheKey ?? channelID, token: result.continuation)
        return ChannelTab(items: result.videos, continuationToken: result.continuation)
    }

    func fetchContinuation(channelID: String, cacheKey: String? = nil) async throws -> ChannelTab<Video>? {
        let resolvedCacheKey = cacheKey ?? channelID
        guard let token = await state.get(resolvedCacheKey) else { return nil }
        let body = Self.continuationBody(token: token)
        let result = try await sendBrowse(body: body, channelID: channelID, kind: "continuation") { root in
            Self.decodeContinuation(root: root, channelID: channelID)
        }
        await state.set(resolvedCacheKey, token: result.continuation)
        return ChannelTab(items: result.videos, continuationToken: result.continuation)
    }

    // MARK: - Networking

    private func sendBrowse(
        body: Data,
        channelID: String,
        kind: String,
        decode: (Any) -> (videos: [Video], continuation: String?)
    ) async throws -> (videos: [Video], continuation: String?) {
        let url = URL(string: "https://www.youtube.com/youtubei/v1/browse?prettyPrint=false")!
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("*/*", forHTTPHeaderField: "Accept")
        request.setValue("https://www.youtube.com", forHTTPHeaderField: "Origin")
        request.setValue("https://www.youtube.com/", forHTTPHeaderField: "Referer")
        request.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/16.2 Safari/605.1.15", forHTTPHeaderField: "User-Agent")
        request.httpBody = body

        log.info("[channel-fallback] POST browse kind=\(kind, privacy: .public) channelID=\(channelID, privacy: .public)")

        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw YouTubeServiceError.network(error)
        }
        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            log.error("[channel-fallback] HTTP \(http.statusCode, privacy: .public) kind=\(kind, privacy: .public) for \(channelID, privacy: .public)")
            throw YouTubeServiceError.network(NSError(domain: "ChannelVideosFallback", code: http.statusCode))
        }

        let root: Any
        do {
            root = try JSONSerialization.jsonObject(with: data)
        } catch {
            log.error("[channel-fallback] JSON parse failed kind=\(kind, privacy: .public): \(String(describing: error), privacy: .public)")
            throw YouTubeServiceError.decoding(error)
        }

        let result = decode(root)
        log.info("[channel-fallback] decoded kind=\(kind, privacy: .public) videos=\(result.videos.count, privacy: .public) hasContinuation=\(result.continuation != nil, privacy: .public)")
        return result
    }

    // MARK: - Request bodies

    private static func initialBrowseBody(channelID: String, params: String) -> Data {
        let payload: [String: Any] = [
            "context": [
                "client": clientContext(),
                "user": ["lockedSafetyMode": false],
                "request": ["useSsl": true]
            ],
            "browseId": channelID,
            "params": params
        ]
        return (try? JSONSerialization.data(withJSONObject: payload)) ?? Data()
    }

    private static func continuationBody(token: String) -> Data {
        let payload: [String: Any] = [
            "context": [
                "client": clientContext(),
                "user": ["lockedSafetyMode": false],
                "request": ["useSsl": true]
            ],
            "continuation": token
        ]
        return (try? JSONSerialization.data(withJSONObject: payload)) ?? Data()
    }

    private static func clientContext() -> [String: Any] {
        [
            "hl": "en",
            "gl": "US",
            "clientName": "WEB",
            "clientVersion": "2.20260213.01.00",
            "deviceMake": "Apple",
            "userAgent": "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/16.2 Safari/605.1.15,gzip(gfe)",
            "osName": "Macintosh",
            "osVersion": "10_15_7",
            "platform": "DESKTOP",
            "clientFormFactor": "UNKNOWN_FORM_FACTOR",
            "browserName": "Safari",
            "browserVersion": "16.2"
        ]
    }

    // MARK: - Decoder

    private static func decodeContinuation(root: Any, channelID: String) -> (videos: [Video], continuation: String?) {
        guard
            let dict = root as? [String: Any],
            let actions = dict["onResponseReceivedActions"] as? [[String: Any]]
        else { return ([], nil) }

        for action in actions {
            let container = (action["appendContinuationItemsAction"] as? [String: Any])
                ?? (action["reloadContinuationItemsCommand"] as? [String: Any])
            guard let items = container?["continuationItems"] as? [[String: Any]] else { continue }
            let result = extractVideos(from: items, channelID: channelID)
            if !result.videos.isEmpty { return result }
        }
        return ([], nil)
    }

    private static func decodeSortToken(root: Any, sort: ChannelVideoSort) -> String? {
        guard
            let dictionary = root as? [String: Any],
            let tabs = ((dictionary["contents"] as? [String: Any])?["twoColumnBrowseResultsRenderer"] as? [String: Any])?["tabs"] as? [[String: Any]],
            let selectedTab = tabs.first(where: { ($0["tabRenderer"] as? [String: Any])?["selected"] as? Bool == true }),
            let renderer = selectedTab["tabRenderer"] as? [String: Any],
            let richGrid = (renderer["content"] as? [String: Any])?["richGridRenderer"] as? [String: Any],
            let chipBar = (richGrid["header"] as? [String: Any])?["chipBarViewModel"] as? [String: Any],
            let rawChips = chipBar["chips"] as? [[String: Any]]
        else { return nil }
        let chips = rawChips.compactMap { $0["chipViewModel"] as? [String: Any] }
        guard chips.indices.contains(sort.chipIndex) else { return nil }
        return (((chips[sort.chipIndex]["tapCommand"] as? [String: Any])?["innertubeCommand"] as? [String: Any])?["continuationCommand"] as? [String: Any])?["token"] as? String
    }

    static func decodeVideosTab(root: Any, channelID: String, tabPath: String) -> (videos: [Video], continuation: String?) {
        guard
            let dict = root as? [String: Any],
            let tabs = (dict["contents"] as? [String: Any])?["twoColumnBrowseResultsRenderer"]
                .flatMap({ ($0 as? [String: Any])?["tabs"] }) as? [[String: Any]]
        else { return ([], nil) }

        let contentTab = tabs.first { tab in
            guard let renderer = tab["tabRenderer"] as? [String: Any] else { return false }
            let url = (((renderer["endpoint"] as? [String: Any])?["commandMetadata"] as? [String: Any])?["webCommandMetadata"] as? [String: Any])?["url"] as? String
            return url?.hasSuffix("/\(tabPath)") ?? false
        } ?? tabs.first { tab in
            guard let renderer = tab["tabRenderer"] as? [String: Any], renderer["selected"] as? Bool == true else { return false }
            let url = (((renderer["endpoint"] as? [String: Any])?["commandMetadata"] as? [String: Any])?["webCommandMetadata"] as? [String: Any])?["url"] as? String
            return url == nil
        }

        guard
            let renderer = contentTab?["tabRenderer"] as? [String: Any],
            let items = ((renderer["content"] as? [String: Any])?["richGridRenderer"] as? [String: Any])?["contents"] as? [[String: Any]]
        else { return ([], nil) }

        return extractVideos(from: items, channelID: channelID)
    }

    private static func extractVideos(from items: [[String: Any]], channelID: String) -> (videos: [Video], continuation: String?) {
        var videos: [Video] = []
        var continuation: String?
        for item in items {
            if let inner = (item["richItemRenderer"] as? [String: Any])?["content"] as? [String: Any] {
                if let r = inner["videoRenderer"] as? [String: Any],
                   let v = ChannelVideoJSONDecoder.video(fromRenderer: r, channelID: channelID) {
                    videos.append(v)
                } else if let r = inner["lockupViewModel"] as? [String: Any],
                          let v = ChannelVideoJSONDecoder.video(fromLockup: r, channelID: channelID) {
                    videos.append(v)
                }
            } else if let cont = item["continuationItemRenderer"] as? [String: Any],
                      let token = (((cont["continuationEndpoint"] as? [String: Any])?["continuationCommand"] as? [String: Any])?["token"]) as? String {
                continuation = token
            }
        }
        return (videos, continuation)
    }
}
