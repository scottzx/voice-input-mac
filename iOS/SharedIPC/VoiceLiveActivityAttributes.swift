import Foundation
#if canImport(ActivityKit)
import ActivityKit

@available(iOS 16.2, *)
public struct VoiceLiveActivityAttributes: ActivityAttributes {
    public struct ContentState: Codable, Hashable {
        public var state: VoiceSessionState
        public var statusText: String
        public var audioLevel: Float
        public var polishEnabled: Bool

        public init(
            state: VoiceSessionState,
            statusText: String,
            audioLevel: Float = 0,
            polishEnabled: Bool = true
        ) {
            self.state = state
            self.statusText = statusText
            self.audioLevel = audioLevel
            self.polishEnabled = polishEnabled
        }
    }

    public var sessionTitle: String

    public init(sessionTitle: String = "Voice Input 离线语音") {
        self.sessionTitle = sessionTitle
    }
}
#endif
