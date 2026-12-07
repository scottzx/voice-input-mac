import Foundation
#if canImport(ActivityKit)
import ActivityKit
#endif

@MainActor
final class LiveActivityCoordinator {
    private var activity: Activity<VoiceLiveActivityAttributes>?
    private var lastUpdateAt: Date = .distantPast
    private var lastState: VoiceSessionState?
    private let minUpdateInterval: TimeInterval = 0.60

    var isActive: Bool {
        #if canImport(ActivityKit)
        if #available(iOS 16.2, *) {
            return activity != nil
        }
        #endif
        return false
    }

    func startIfNeeded(polishEnabled: Bool) {
        #if canImport(ActivityKit)
        guard #available(iOS 16.2, *) else { return }
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        guard activity == nil else { return }

        let attributes = VoiceLiveActivityAttributes()
        let state = VoiceLiveActivityAttributes.ContentState(
            state: .ready,
            statusText: VoiceSessionState.ready.shortLabel,
            audioLevel: 0,
            polishEnabled: polishEnabled
        )
        do {
            let content = ActivityContent(state: state, staleDate: nil)
            activity = try Activity.request(attributes: attributes, content: content, pushType: nil)
            lastUpdateAt = Date()
            lastState = .ready
        } catch {
            activity = nil
        }
        #endif
    }

    func update(
        state: VoiceSessionState,
        statusText: String,
        audioLevel: Float,
        polishEnabled: Bool,
        force: Bool = false
    ) {
        #if canImport(ActivityKit)
        guard #available(iOS 16.2, *) else { return }
        guard let activity else { return }

        let now = Date()
        let stateChanged = lastState != state
        if !force, !stateChanged, now.timeIntervalSince(lastUpdateAt) < minUpdateInterval {
            return
        }

        let content = ActivityContent(
            state: VoiceLiveActivityAttributes.ContentState(
                state: state,
                statusText: statusText,
                audioLevel: audioLevel,
                polishEnabled: polishEnabled
            ),
            staleDate: nil
        )
        Task {
            await activity.update(content)
        }
        lastUpdateAt = now
        lastState = state
        #endif
    }

    func endImmediately() {
        #if canImport(ActivityKit)
        guard #available(iOS 16.2, *) else { return }
        guard let activity else { return }
        let finalContent = ActivityContent(
            state: VoiceLiveActivityAttributes.ContentState(
                state: .inactive,
                statusText: VoiceSessionState.inactive.shortLabel,
                audioLevel: 0,
                polishEnabled: true
            ),
            staleDate: nil
        )
        Task {
            await activity.end(finalContent, dismissalPolicy: .immediate)
        }
        self.activity = nil
        lastState = nil
        #endif
    }
}
