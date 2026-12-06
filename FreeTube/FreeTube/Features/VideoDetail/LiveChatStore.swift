import Foundation
import Observation

/// Owns the one live-chat session, keyed by video. The player only sets
/// `liveChatPresented`; asking for a session for another video replaces the old one and
/// stopping polling keeps the session so reopening resumes without a new bootstrap.
@available(iOS 17.0, *)
@Observable
@MainActor
final class LiveChatStore {
    static let shared = LiveChatStore()

    private(set) var session: LiveChatViewModel?

    private init() {}

    func session(for videoID: String) -> LiveChatViewModel {
        if let session, session.videoID == videoID { return session }
        session?.stopPolling()
        let next = LiveChatViewModel(videoID: videoID)
        session = next
        return next
    }

    func stopPolling() {
        session?.stopPolling()
    }

    func clear() {
        session?.stopPolling()
        session = nil
    }
}
