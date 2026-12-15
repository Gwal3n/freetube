import Foundation
import XCTest
@testable import FreeTube

@MainActor
final class ChannelLoadingTests: XCTestCase {
    func testPublicChannelAvatarFallbackAcceptsOnlyYouTubeArtwork() {
        let html = #"<meta property="og:image" content="https://yt3.googleusercontent.com/avatar=s900">"#
        XCTAssertEqual(
            ChannelAvatarService.avatarURL(in: html)?.absoluteString,
            "https://yt3.googleusercontent.com/avatar=s900"
        )
        let unrelated = #"<meta property="og:image" content="https://example.com/avatar.png">"#
        XCTAssertNil(ChannelAvatarService.avatarURL(in: unrelated))
    }

    func testHighResolutionAvatarSwapsYouTubeSizeToken() {
        XCTAssertEqual(
            ChannelAvatarService.highResolutionURL(
                URL(string: "https://yt3.googleusercontent.com/abc=s176-c-k-c0x00ffffff-no-rj")!
            ).absoluteString,
            "https://yt3.googleusercontent.com/abc=s0-c-k-c0x00ffffff-no-rj"
        )
        XCTAssertEqual(
            ChannelAvatarService.highResolutionURL(
                URL(string: "https://yt3.googleusercontent.com/avatar=s900")!
            ).absoluteString,
            "https://yt3.googleusercontent.com/avatar=s0"
        )
        XCTAssertEqual(
            ChannelAvatarService.highResolutionURL(
                URL(string: "https://yt3.ggpht.com/-abc/AAAAAAAAAAI/AAAAAAAAAAA/def/s240-c-k-no-mo-rj-c0xffffff/photo.jpg")!
            ).absoluteString,
            "https://yt3.ggpht.com/-abc/AAAAAAAAAAI/AAAAAAAAAAA/def/s0-c-k-no-mo-rj-c0xffffff/photo.jpg"
        )
        XCTAssertEqual(
            ChannelAvatarService.highResolutionURL(
                URL(string: "https://yt3.ggpht.com/avatar-example")!
            ).absoluteString,
            "https://yt3.ggpht.com/avatar-example"
        )
        XCTAssertEqual(
            ChannelAvatarService.highResolutionURL(
                URL(string: "https://example.com/photo=s88-c-k")!
            ).absoluteString,
            "https://example.com/photo=s88-c-k"
        )
    }

    func testCancelledAppearanceAndReopeningShareTheRequest() async {
        let service = ChannelLoadingFixture()
        service.allowSuccess()
        service.holdRequests = true
        let model = ChannelViewModel(channelID: "test-channel", service: service, cache: ChannelDetailsCache())
        let appearance = Task { await model.load() }
        await service.waitForRequest()
        appearance.cancel()

        // The queued completion runs when the reopened caller yields to the shared request.
        // No real networking, arbitrary delays, or reliance on a cancelled URLSession task.
        let completion = Task { service.completeRequest() }
        await model.load()
        await completion.value
        await appearance.value

        XCTAssertEqual(service.requestCount, 1)
        XCTAssertEqual(model.details?.channel.id, "test-channel")
        XCTAssertFalse(model.isLoading)
        XCTAssertFalse(model.initialLoadFailed)
        XCTAssertNil(model.errorState)
    }

    func testFailureRemainsRecoverableAfterToastDismissal() async {
        let service = ChannelLoadingFixture()
        let model = ChannelViewModel(channelID: "test-channel", service: service, cache: ChannelDetailsCache())
        await model.load()
        XCTAssertTrue(model.initialLoadFailed)
        XCTAssertFalse(model.isLoading)
        XCTAssertNil(model.details)

        model.errorState = nil
        XCTAssertTrue(model.initialLoadFailed)
        service.allowSuccess()
        await model.load()
        XCTAssertFalse(model.initialLoadFailed)
        XCTAssertFalse(model.isLoading)
        XCTAssertNil(model.errorState)
        XCTAssertEqual(model.details?.channel.id, "test-channel")
    }

    func testCancellationIsNotPresentedAsFailure() async {
        let service = ChannelLoadingFixture()
        service.cancelRequests()
        let model = ChannelViewModel(channelID: "test-channel", service: service, cache: ChannelDetailsCache())
        await model.load()
        XCTAssertFalse(model.initialLoadFailed)
        XCTAssertFalse(model.isLoading)
        XCTAssertNil(model.errorState)
        XCTAssertNil(model.details)
        service.allowSuccess()
        await model.load()
        XCTAssertEqual(model.details?.channel.id, "test-channel")
        XCTAssertFalse(model.isLoading)
    }

    func testPullRefreshKeepsPreviouslyLoadedChannelOnFailure() async {
        let service = ChannelLoadingFixture()
        service.allowSuccess()
        let model = ChannelViewModel(channelID: "test-channel", service: service, cache: ChannelDetailsCache())
        await model.load()
        XCTAssertEqual(model.details?.channel.id, "test-channel")

        service.failRequests()
        await model.refresh()

        XCTAssertEqual(model.details?.channel.id, "test-channel")
        XCTAssertNotNil(model.errorState)
        XCTAssertFalse(model.isRefreshing)
        XCTAssertEqual(service.requestCount, 2)
    }

    func testReopenedChannelShowsCachedPageWhileRevalidationFails() async {
        let cache = ChannelDetailsCache()
        let service = ChannelLoadingFixture()
        service.allowSuccess()
        let first = ChannelViewModel(channelID: "test-channel", service: service, cache: cache)
        await first.load()

        service.failRequests()
        let reopened = ChannelViewModel(channelID: "test-channel", service: service, cache: cache)
        await reopened.load()

        XCTAssertEqual(reopened.details?.channel.id, "test-channel")
        XCTAssertFalse(reopened.initialLoadFailed)
        XCTAssertFalse(reopened.isLoading)
        XCTAssertEqual(service.requestCount, 2)
    }

    func testChannelCacheEvictsLeastRecentlyUsedAndExpiredEntries() {
        let cache = ChannelDetailsCache(capacity: 2, lifetime: 60)
        let start = Date(timeIntervalSince1970: 0)
        cache.store(Self.details(id: "a"), for: "a", now: start)
        cache.store(Self.details(id: "b"), for: "b", now: start)
        XCTAssertNotNil(cache.details(for: "a", now: start))
        cache.store(Self.details(id: "c"), for: "c", now: start)

        XCTAssertNil(cache.details(for: "b", now: start))
        XCTAssertNotNil(cache.details(for: "a", now: start))
        XCTAssertNil(cache.details(for: "c", now: start.addingTimeInterval(61)))
    }

    private static func details(id: String) -> ChannelDetails {
        ChannelDetails(
            channel: Channel(id: id, name: id, handle: nil, thumbnailURL: nil,
                             bannerURL: nil, subscriberCount: nil, videoCount: nil,
                             isSubscribed: false, descriptionText: nil),
            videos: ChannelTab(items: [], continuationToken: nil),
            shorts: ChannelTab(items: [], continuationToken: nil),
            directs: ChannelTab(items: [], continuationToken: nil),
            playlists: ChannelTab(items: [], continuationToken: nil)
        )
    }
}

@MainActor
private final class ChannelLoadingFixture: ChannelServicing {
    var holdRequests = false
    private(set) var requestCount = 0
    private var pendingRequest: CheckedContinuation<Void, Never>?
    private var requestStarted: CheckedContinuation<Void, Never>?
    private var succeeds = false
    private var cancels = false

    func allowSuccess() {
        succeeds = true
        cancels = false
    }
    func failRequests() { succeeds = false }
    func cancelRequests() { cancels = true }

    func waitForRequest() async {
        if pendingRequest != nil { return }
        await withCheckedContinuation { requestStarted = $0 }
    }

    func completeRequest() {
        pendingRequest?.resume()
        pendingRequest = nil
    }

    func fetchChannel(id: String) async throws -> ChannelDetails {
        requestCount += 1
        if holdRequests {
            await withCheckedContinuation { continuation in
                pendingRequest = continuation
                requestStarted?.resume()
                requestStarted = nil
            }
        }
        if cancels { throw CancellationError() }
        guard succeeds else { throw URLError(.notConnectedToInternet) }
        return ChannelDetails(
            channel: Channel(id: id, name: "Test", handle: nil, thumbnailURL: nil,
                             bannerURL: nil, subscriberCount: nil, videoCount: nil,
                             isSubscribed: false, descriptionText: nil),
            videos: ChannelTab(items: [], continuationToken: nil),
            shorts: ChannelTab(items: [], continuationToken: nil),
            directs: ChannelTab(items: [], continuationToken: nil),
            playlists: ChannelTab(items: [], continuationToken: nil)
        )
    }

    func fetchChannelMetadata(id: String) async throws -> Channel { throw URLError(.unsupportedURL) }
    func fetchLatestVideos(channelID: String) async throws -> [Video] { throw URLError(.unsupportedURL) }
    func fetchVideos(channelID: String, sort: ChannelVideoSort) async throws -> ChannelTab<Video> {
        throw URLError(.unsupportedURL)
    }
    func fetchVideosNextPage(channelID: String, sort: ChannelVideoSort) async throws -> ChannelTab<Video> {
        throw URLError(.unsupportedURL)
    }
    func fetchVideosNextPage(channelID: String) async throws -> ChannelTab<Video> {
        throw URLError(.unsupportedURL)
    }
    func fetchShortsNextPage(channelID: String) async throws -> ChannelTab<Video> {
        throw URLError(.unsupportedURL)
    }
    func fetchDirectsNextPage(channelID: String) async throws -> ChannelTab<Video> {
        throw URLError(.unsupportedURL)
    }
    func fetchPlaylistsNextPage(channelID: String) async throws -> ChannelTab<Playlist> {
        throw URLError(.unsupportedURL)
    }
}
