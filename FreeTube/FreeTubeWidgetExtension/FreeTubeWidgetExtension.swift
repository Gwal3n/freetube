import ActivityKit
import SwiftUI
import WidgetKit

struct DownloadActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var title: String
        var progress: Double
        var status: String
    }
}

struct DownloadLiveActivityView: View {
    let state: DownloadActivityAttributes.ContentState

    private var percent: Int {
        Int((min(max(state.progress, 0), 1) * 100).rounded())
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: "arrow.down.circle.fill")
                    .font(.title2)
                VStack(alignment: .leading, spacing: 2) {
                    Text(state.title)
                        .font(.headline)
                        .lineLimit(1)
                    Text(state.status)
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.7))
                }
                Spacer(minLength: 8)
                Text("\(percent)%")
                    .font(.caption.weight(.semibold))
                    .monospacedDigit()
            }
            ProgressView(value: min(max(state.progress, 0), 1))
                .progressViewStyle(.linear)
                .tint(.white)
        }
        .foregroundStyle(.white)
        .padding(16)
    }
}

struct DownloadLiveActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: DownloadActivityAttributes.self) { context in
            DownloadLiveActivityView(state: context.state)
                .activityBackgroundTint(Color.black.opacity(0.7))
                .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            let percent = Int((min(max(context.state.progress, 0), 1) * 100).rounded())
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Image(systemName: "arrow.down.circle.fill")
                        .font(.title2)
                        .foregroundStyle(.white)
                        .padding(.leading, 4)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Text("\(percent)%")
                        .font(.caption.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(.white)
                        .padding(.trailing, 4)
                }
                DynamicIslandExpandedRegion(.center) {
                    Text(context.state.title)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(spacing: 6) {
                        ProgressView(value: min(max(context.state.progress, 0), 1))
                            .progressViewStyle(.linear)
                            .tint(.white)
                        Text(context.state.status)
                            .font(.caption2)
                            .foregroundStyle(.white.opacity(0.7))
                    }
                    .padding(.horizontal, 8)
                }
            } compactLeading: {
                Image(systemName: "arrow.down.circle.fill")
                    .foregroundStyle(.white)
            } compactTrailing: {
                Text("\(percent)%")
                    .font(.caption2.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(.white)
                    .frame(width: 38)
            } minimal: {
                Image(systemName: "arrow.down.circle.fill")
                    .foregroundStyle(.white)
            }
        }
    }
}

@main
struct FreeTubeWidgetExtensionBundle: WidgetBundle {
    var body: some Widget {
        DownloadLiveActivityWidget()
    }
}
