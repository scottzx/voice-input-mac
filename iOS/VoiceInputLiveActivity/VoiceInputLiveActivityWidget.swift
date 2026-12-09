import ActivityKit
import SwiftUI
import WidgetKit

@available(iOS 16.2, *)
struct VoiceInputLiveActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: VoiceLiveActivityAttributes.self) { context in
            VoiceLiveActivityLockView(context: context)
                .activityBackgroundTint(YiJieTheme.emeraldDeep)
                .activitySystemActionForegroundColor(YiJieTheme.goldLight)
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
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(YiJieTheme.onDarkPrimary)
                        .lineLimit(2)
                        .multilineTextAlignment(.center)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    HStack {
                        if context.state.polishEnabled {
                            Text("润色")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(YiJieTheme.goldLight)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 4)
                                .background(YiJieTheme.emerald, in: Capsule())
                                .overlay(Capsule().strokeBorder(YiJieTheme.goldLineDark, lineWidth: 0.75))
                        }
                        Spacer()
                        Link("停止", destination: URL(string: "voiceinput://stop")!)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(YiJieTheme.goldLight)
                    }
                }
            } compactLeading: {
                VoiceLiveActivityIcon(state: context.state.state, large: false)
            } compactTrailing: {
                if context.state.state == .listening || context.state.state == .capturing {
                    VoiceLiveActivityLevelBar(level: context.state.audioLevel)
                        .frame(width: 22, height: 14)
                } else {
                    Text(compactBadge(for: context.state.state))
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(YiJieTheme.onDarkBody)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                }
            } minimal: {
                VoiceLiveActivityIcon(state: context.state.state, large: false)
            }
            .keylineTint(YiJieTheme.goldLight)
        }
    }

    private func compactBadge(for state: VoiceSessionState) -> String {
        switch state {
        case .inactive: return "关闭"
        case .preparing: return "加载"
        case .ready: return "待命"
        case .listening, .capturing: return "听写"
        case .transcribing: return "识别"
        case .polishing: return "润色"
        case .error: return "异常"
        }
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
                    .foregroundStyle(YiJieTheme.onDarkPrimary)
                Text(context.state.statusText)
                    .font(.subheadline)
                    .foregroundStyle(YiJieTheme.onDarkBody)
                VoiceLiveActivityLevelBar(level: context.state.audioLevel)
                    .frame(height: 10)
            }
            Spacer(minLength: 8)
            Link("停止", destination: URL(string: "voiceinput://stop")!)
                .font(.caption.weight(.semibold))
                .foregroundStyle(YiJieTheme.goldLight)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .overlay(Capsule().strokeBorder(YiJieTheme.goldLineDark, lineWidth: 1))
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
        // 锁屏条故意保持深墨绿品牌底，不跟随浅色壁纸；onDark* 在墨绿上对比足够。
        // 背景出血并忽略外层安全区，避免 96pt 高度里把电平条裁出去。
        .background(YiJieTheme.emeraldDeep.ignoresSafeArea())
        .ignoresSafeArea()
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
            return YiJieTheme.recordingOnDark
        case .ready, .transcribing, .polishing:
            return YiJieTheme.goldLight
        case .error:
            return YiJieTheme.destructive
        default:
            return YiJieTheme.onDarkMuted
        }
    }
}

@available(iOS 16.2, *)
private struct VoiceLiveActivityLevelBar: View {
    let level: Float

    var body: some View {
        let normalized = max(0, min(1, level))
        let weights: [Float] = [0.55, 0.85, 1.0, 0.85, 0.55]
        let thresholds: [Float] = [0.08, 0.22, 0.38, 0.56, 0.74]
        HStack(alignment: .center, spacing: 2) {
            ForEach(0..<5, id: \.self) { index in
                let active = normalized >= thresholds[index]
                let h = active ? max(5, 4 + CGFloat(normalized * weights[index]) * 10) : 4
                RoundedRectangle(cornerRadius: 1)
                    .fill(active ? YiJieTheme.goldLight : YiJieTheme.goldLight.opacity(0.28))
                    .frame(width: 2.5, height: h)
            }
        }
    }
}
