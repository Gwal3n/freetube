import Foundation

struct SavedMoment: Codable, Hashable, Identifiable, Sendable {
    let id: UUID
    let video: Video
    let time: TimeInterval
    var label: String?
    let savedAt: Date

    var timestampText: String {
        PlaybackTime.position(time)
    }
}
