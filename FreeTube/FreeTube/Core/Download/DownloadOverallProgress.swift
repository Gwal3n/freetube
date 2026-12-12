import Foundation

/// One monotonic estimate for a multi-track transfer. Every phase reports the bytes written out of
/// the bytes both tracks need, so the bar follows the transfer instead of jumping when the audio
/// starts; the last sliver belongs to saving the file. 100% belongs to the manager's validated
/// `.completed` state, not to a finished phase.
struct DownloadOverallProgress {
    private(set) var value: Double = 0

    mutating func update(_ fraction: Double, phase: String) -> Double {
        let fraction = fraction.isFinite ? min(1, max(0, fraction)) : 0
        let estimate = phase == "muxing" ? 0.98 + fraction * 0.01 : fraction * 0.98
        value = max(value, estimate)
        return value
    }
}
