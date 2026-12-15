import Foundation

struct SubscriptionFeedSnapshot: Sendable {
    let video: Video
    let sortDate: Date
    let refreshedAt: Date
}
