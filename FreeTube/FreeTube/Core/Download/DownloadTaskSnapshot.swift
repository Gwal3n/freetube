import Foundation

/// Public-facing snapshot of a download. DownloadManager exposes these through observable state.
struct DownloadTaskSnapshot: Identifiable, Sendable {
    enum State: Sendable, Equatable {
        /// Resolving the playback source; no bytes have arrived yet.
        case preparing
        case queued
        case downloading(progress: Double)
        case paused
        case completed(URL)
        case failed(String)
    }

    let id: String
    let videoID: String
    let title: String
    let state: State
    let createdAt: Date
}
