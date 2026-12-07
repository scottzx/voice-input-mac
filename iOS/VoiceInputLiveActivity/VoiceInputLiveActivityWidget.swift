import ActivityKit
import SwiftUI
import WidgetKit

@available(iOS 16.2, *)
struct VoiceInputLiveActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: VoiceLiveActivityAttributes.self) { context in
            VoiceLiveActivityLockView(context: context)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    VoiceLiveActivityIcon(state: context.state.state, large: true)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    VoiceLiveActivityLevelBar(level: context.state.audioLevel)
                        .frame(width: 52)
                }
                DynamicIslandExpandedRegion(.center) {
                    Text(context.state.statusText)
                        .font(.subheadline)
                        .lineLimit(2)
                        .multilineTextAlignment(.center)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    HStack {
                        if context.state.polishEnabled {
                            Text("润色")
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(.ultraThinMaterial, in: Capsule())
                        }
                        Spacer()
                        Link("停止", destination: URL(string: "voiceinput://stop")!)
                            .font(.caption.weight(.semibold))
                    }
                }
            } compactLeading: {
                VoiceLiveActivityIcon(state: context.state.state, large: false)
            } compactTrailing: {
                if context.state.state.isBusy {
                    VoiceLiveActivityLevelBar(level: context.state.audioLevel)
                        .frame(width: 24)
                } else {
                    Text(shortStatus(context.state.statusText))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            } minimal: {
                VoiceLiveActivityIcon(state: context.state.state, large: false)
            }
        }
    }

    private func shortStatus(_ text: String) -> String {
        if text.count <= 4 { return text }
        return String(text.prefix(3)) + "…"
    }
}

@available(iOS 16.2, *)
private struct VoiceLiveActivityLockView: View {
    let context: ActivityViewContext<VoiceLiveActivityAttributes>

    var body: some View {
        HStack(spacing: 12) {
            VoiceLiveActivityIcon(state: context.state.state, large: true)
            VStack(alignment: .leading, spacing: 4) {
                Text(context.attributes.sessionTitle)
                    .font(.headline)
                Text(context.state.statusText)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                VoiceLiveActivityLevelBar(level: context.state.audioLevel)
                    .frame(height: 8)
            }
            Spacer(minLength: 8)
            Link("停止", destination: URL(string: "voiceinput://stop")!)
                .font(.subheadline.weight(.semibold))
        }
        .padding(.vertical, 4)
    }
}

@available(iOS 16.2, *)
private struct VoiceLiveActivityIcon: View {
    let state: VoiceSessionState
    let large: Bool

    var body: some View {
        Image(systemName: iconName)
            .font(large ? .title2 : .caption)
            .foregroundStyle(tint)
    }

    private var iconName: String {
        switch state {
        case .listening, .capturing:
            return "mic.fill"
        case .transcribing, .polishing:
            return "waveform"
        case .preparing:
            return "hourglass"
        case .error:
            return "exclamationmark.triangle.fill"
        case .ready:
            return "mic"
        case .inactive:
            return "mic.slash"
        }
    }

    private var tint: Color {
        switch state {
        case .listening, .capturing:
            return .red
        case .error:
            return .orange
        case .ready:
            return .blue
        default:
            return .secondary
        }
    }
}

@available(iOS 16.2, *)
private struct VoiceLiveActivityLevelBar: View {
    let level: Float

    var body: some View {
        GeometryReader { geo in
            HStack(alignment: .bottom, spacing: 2) {
                ForEach(0..<5, id: \.self) { index in
                    let threshold = Float(index + 1) / 5
                    let active = level >= threshold * 0.55
                    RoundedRectangle(cornerRadius: 1)
                        .fill(active ? Color.blue : Color.secondary.opacity(0.35))
                        .frame(height: active ? CGFloat(6 + index * 2) : 4)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        }
    }
}
