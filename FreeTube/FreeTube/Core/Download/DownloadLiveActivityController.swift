import ActivityKit
import Foundation

@available(iOS 17.0, *)
@MainActor
final class DownloadLiveActivityController {
    static let shared = DownloadLiveActivityController()

    private let log = AppLog(subsystem: "com.leshko.freetube", category: "LiveActivity")
    private var activity: Activity<DownloadActivityAttributes>?
    private var latestState: DownloadActivityAttributes.ContentState?
    private var lastState: DownloadActivityAttributes.ContentState?
    private var lastUpdateAt = Date.distantPast
    private var updateTask: Task<Void, Never>?
    private var handledTerminalIDs: Set<String> = []
    private var didLogDisabled = false

    private init() {}

    func sync(tasks: [DownloadTaskSnapshot]) {
        if let active = tasks.first(where: { $0.state.isActiveForLiveActivity }) {
            enqueue(Self.state(for: active))
            return
        }
        if let terminal = tasks.first(where: {
            $0.state.isTerminalForLiveActivity && !handledTerminalIDs.contains($0.id)
        }) {
            handledTerminalIDs.insert(terminal.id)
            finish(with: Self.state(for: terminal))
            return
        }
        if activity != nil, tasks.allSatisfy({ !$0.state.isTerminalForLiveActivity }) {
            endCurrentActivity()
        }
    }

    private func enqueue(_ state: DownloadActivityAttributes.ContentState) {
        latestState = state
        guard updateTask == nil else { return }
        let delay = max(0, 0.75 - Date().timeIntervalSince(lastUpdateAt))
        updateTask = Task { [weak self] in
            if delay > 0 {
                try? await Task.sleep(for: .seconds(delay))
            }
            guard let self, !Task.isCancelled else { return }
            await self.flush()
            self.updateTask = nil
            if self.latestState != self.lastState {
                self.enqueue(self.latestState ?? state)
            }
        }
    }

    private func flush() async {
        guard let state = latestState else { return }
        if state == lastState, activity?.activityState == .active { return }
        guard let activity = ensureActivity(initialState: state) else { return }
        lastState = state
        lastUpdateAt = Date()
        await activity.update(ActivityContent(state: state, staleDate: Date().addingTimeInterval(60)))
    }

    private func ensureActivity(
        initialState: DownloadActivityAttributes.ContentState
    ) -> Activity<DownloadActivityAttributes>? {
        if let activity, activity.activityState == .active { return activity }
        if let existing = Activity<DownloadActivityAttributes>.activities.first(where: {
            $0.activityState == .active
        }) {
            activity = existing
            return existing
        }
        guard ActivityAuthorizationInfo().areActivitiesEnabled else {
            if !didLogDisabled {
                didLogDisabled = true
                log.info("Live Activities are disabled")
            }
            return nil
        }
        do {
            let content = ActivityContent(state: initialState, staleDate: nil)
            let requested = try Activity.request(
                attributes: DownloadActivityAttributes(),
                content: content,
                pushType: nil
            )
            log.info("Started download Live Activity")
            activity = requested
            lastState = initialState
            lastUpdateAt = Date()
            return requested
        } catch {
            log.error("Could not start download Live Activity: \(String(describing: error), privacy: .public)")
            return nil
        }
    }

    private func finish(with state: DownloadActivityAttributes.ContentState) {
        latestState = state
        updateTask?.cancel()
        updateTask = nil
        guard let activity = ensureActivity(initialState: state) else { return }
        self.activity = nil
        lastState = nil
        lastUpdateAt = .distantPast
        Task {
            let content = ActivityContent(state: state, staleDate: nil)
            await activity.end(content, dismissalPolicy: .after(Date().addingTimeInterval(5)))
        }
    }

    private func endCurrentActivity() {
        updateTask?.cancel()
        updateTask = nil
        latestState = nil
        lastState = nil
        lastUpdateAt = .distantPast
        guard let activity = activity ?? Activity<DownloadActivityAttributes>.activities.last else { return }
        self.activity = nil
        Task {
            await activity.end(nil, dismissalPolicy: .immediate)
        }
    }

    private static func state(
        for snapshot: DownloadTaskSnapshot
    ) -> DownloadActivityAttributes.ContentState {
        switch snapshot.state {
        case .queued:
            return .init(title: snapshot.title, progress: 0, status: "Queued")
        case .preparing:
            return .init(title: snapshot.title, progress: 0, status: "Preparing…")
        case .downloading(let progress):
            return .init(title: snapshot.title, progress: min(max(progress, 0), 1), status: "Downloading")
        case .paused:
            return .init(title: snapshot.title, progress: 0, status: "Paused")
        case .completed:
            return .init(title: snapshot.title, progress: 1, status: "Downloaded")
        case .failed:
            return .init(title: snapshot.title, progress: 0, status: "Download failed")
        }
    }
}

private extension DownloadTaskSnapshot.State {
    var isActiveForLiveActivity: Bool {
        switch self {
        case .queued, .preparing, .downloading, .paused:
            return true
        case .completed, .failed:
            return false
        }
    }

    var isTerminalForLiveActivity: Bool {
        switch self {
        case .completed, .failed:
            return true
        case .queued, .preparing, .downloading, .paused:
            return false
        }
    }
}
