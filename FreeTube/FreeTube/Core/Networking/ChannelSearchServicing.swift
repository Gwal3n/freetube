import Foundation

protocol ChannelSearchServicing: Sendable {
    func searchChannel(channelID: String, query: String) async throws -> SearchResult
    func fetchMoreChannelSearch(channelID: String, continuation: String) async throws -> SearchResult
}
