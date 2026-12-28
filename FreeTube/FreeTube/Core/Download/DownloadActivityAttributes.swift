import ActivityKit
import Foundation

@available(iOS 17.0, *)
struct DownloadActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var title: String
        var progress: Double
        var status: String
    }
}
