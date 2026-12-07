import Foundation

/// A playback position or length, written `m:ss`, or `h:mm:ss` from an hour.
nonisolated enum PlaybackTime {
    /// Truncated to the second, where a label names an exact frame.
    static func position(_ seconds: TimeInterval) -> String {
        label(whole(seconds), keepsHours: false)
    }

    /// Rounded to the second, as a length reads: 4:39.7 is 4:40.
    static func length(_ seconds: TimeInterval) -> String {
        label(whole(seconds, rounds: true), keepsHours: false)
    }

    /// Rounded, keeping the hours field once the video is an hour long, so the label cannot
    /// change width while a seek gesture moves it.
    static func seekTarget(_ seconds: TimeInterval, in duration: TimeInterval) -> String {
        label(whole(seconds, rounds: true), keepsHours: whole(duration) >= 3_600)
    }

    /// Truncated behind the live edge: `-0:42`.
    static func offset(_ seconds: TimeInterval) -> String {
        "-" + label(whole(seconds), keepsHours: false)
    }

    /// Clamped before the conversion: `Int(_:)` traps on a value past `Int`'s range, and a
    /// `SavedMoment` time comes from a backup file.
    private static func whole(_ seconds: TimeInterval, rounds: Bool = false) -> Int {
        guard seconds.isFinite else { return 0 }
        let value = rounds ? seconds.rounded() : seconds.rounded(.towardZero)
        return Int(min(max(0, value), Double(Int32.max)))
    }

    private static func label(_ total: Int, keepsHours: Bool) -> String {
        if total >= 3_600 || keepsHours {
            return String(format: "%d:%02d:%02d", total / 3_600, (total % 3_600) / 60, total % 60)
        }
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}
