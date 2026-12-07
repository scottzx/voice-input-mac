import SwiftUI
import UIKit
import UniformTypeIdentifiers

private enum AppTab: Hashable {
    case voice
    case proofread
    case settings
}

struct ContentView: View {
    @EnvironmentObject private var controller: IOSVoiceController
    @State private var selectedTab: AppTab = .voice
    @State private var showLLMImporter = false
    @State private var alertMessage: String?
    @State private var hotwordDraft: HotwordCorrectionDraft?
    @State private var copiedToastText: String?

    var body: some View {
        TabView(selection: $selectedTab) {
            VoiceHomeTab(
                onCopy: copyWithToast,
                onCorrect: { raw in hotwordDraft = HotwordCorrectionDraft(sampleText: raw) },
                onGoModels: { selectedTab = .settings }
            )
            .tabItem {
                Label("语音", systemImage: "mic.fill")
            }
            .tag(AppTab.voice)

            ProofreadTab(
                onCopy: copyWithToast,
                onCorrect: { raw in hotwordDraft = HotwordCorrectionDraft(sampleText: raw) },
                onAddRule: { hotwordDraft = HotwordCorrectionDraft(sampleText: "") }
            )
            .tabItem {
                Label("校对", systemImage: "text.badge.checkmark")
            }
            .tag(AppTab.proofread)

            SettingsTab(
                showLLMImporter: $showLLMImporter,
                alertMessage: $alertMessage
            )
            .tabItem {
                Label("设置", systemImage: "slider.horizontal.3")
            }
            .tag(AppTab.settings)
        }
        .tint(.primary)
        .overlay(alignment: .top) {
            if let toast = copiedToastText {
                Text(toast)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(.black.opacity(0.78), in: Capsule())
                    .padding(.top, 12)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.easeInOut(duration: 0.2), value: copiedToastText)
        .fileImporter(
            isPresented: $showLLMImporter,
            allowedContentTypes: [UTType(filenameExtension: "gguf") ?? .data],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                guard let url = urls.first else { return }
                do {
                    try controller.modelManager.importLLM(from: url)
                } catch {
                    alertMessage = error.localizedDescription
                }
            case .failure(let error):
                alertMessage = error.localizedDescription
            }
        }
        .alert("提示", isPresented: Binding(
            get: { alertMessage != nil },
            set: { if !$0 { alertMessage = nil } }
        )) {
            Button("好", role: .cancel) {}
        } message: {
            Text(alertMessage ?? "")
        }
        .sheet(isPresented: $controller.isWakeSheetPresented) {
            WakeSessionSheet()
                .environmentObject(controller)
                .presentationDetents([.height(340), .medium])
                .presentationDragIndicator(.visible)
        }
        .sheet(item: $hotwordDraft) { draft in
            AddHotwordSheet(sampleText: draft.sampleText) { wrong, correct in
                controller.addHotwordRule(wrong: wrong, correct: correct)
                showToast("已加入热词：\(wrong) → \(correct)")
            }
            .presentationDetents([.height(340), .medium])
            .presentationDragIndicator(.visible)
        }
    }

    private func copyWithToast(_ text: String) {
        controller.copyToPasteboard(text)
        showToast("已复制到剪贴板")
    }

    private func showToast(_ message: String) {
        copiedToastText = message
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) {
            if copiedToastText == message {
                copiedToastText = nil
            }
        }
    }
}

// MARK: - Tab 1: Voice Home

private struct VoiceHomeTab: View {
    @EnvironmentObject private var controller: IOSVoiceController
    let onCopy: (String) -> Void
    let onCorrect: (String) -> Void
    let onGoModels: () -> Void

    var body: some View {
        NavigationStack {
            List {
                heroCardSection
                trialSection
                quickPreferencesSection
            }
            .navigationTitle("语音输入")
            .listStyle(.insetGrouped)
        }
    }

    private var heroCardSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 12) {
                    ZStack {
                        Circle()
                            .fill(Color.primary.opacity(0.07))
                            .frame(width: 44, height: 44)
                        Image(systemName: heroIcon)
                            .font(.body.weight(.semibold))
                            .foregroundStyle(.primary)
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Circle()
                                .fill(statusDotColor)
                                .frame(width: 7, height: 7)
                            Text(controller.sessionActive ? "后台语音已开启" : "后台语音未开启")
                                .font(.headline)
                        }
                        Text(heroSubtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }

                if let error = controller.errorMessage {
                    Text(error)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                // Unified monochrome capability chips (no rainbow color clash).
                HStack(spacing: 6) {
                    StatusPill(label: controller.modelManager.asrStatus.isReady ? "SenseVoice 就绪" : "缺识别模型")
                    StatusPill(label: llmPillLabel)
                    if controller.memoryFootprintMB > 0 {
                        StatusPill(label: "\(controller.memoryFootprintMB) MB")
                    }
                }

                if !controller.modelManager.asrStatus.isReady {
                    Button {
                        onGoModels()
                    } label: {
                        Label("前往「设置」下载离线模型", systemImage: "arrow.down.circle")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                    }
                    .buttonStyle(InkButtonStyle(prominent: true))
                } else {
                    Button {
                        controller.toggleSession()
                    } label: {
                        Label(
                            controller.sessionActive ? "停止后台语音会话" : "开启后台语音会话",
                            systemImage: controller.sessionActive ? "stop.fill" : "waveform"
                        )
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                    }
                    .buttonStyle(InkButtonStyle(prominent: !controller.sessionActive))
                }
            }
            .padding(.vertical, 6)
        }
    }

    private var trialSection: some View {
        Section {
            HStack(spacing: 12) {
                Button {
                    controller.toggleTrialDictation()
                } label: {
                    HStack(spacing: 6) {
                        if controller.isActivelyListening {
                            Circle()
                                .fill(Color(red: 0.88, green: 0.24, blue: 0.22))
                                .frame(width: 7, height: 7)
                        } else {
                            Image(systemName: "mic.fill")
                                .font(.caption.weight(.semibold))
                        }
                        Text(controller.isActivelyListening ? "结束试麦" : "开始试麦")
                            .font(.subheadline.weight(.semibold))
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 9)
                }
                .buttonStyle(InkButtonStyle(prominent: !controller.isActivelyListening))

                Spacer()

                VStack(alignment: .trailing, spacing: 4) {
                    LevelMeter(level: controller.audioLevel)
                    Text(controller.activeMicRoute)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .padding(.vertical, 2)

            if !controller.trialFinalText.isEmpty || !controller.trialRawText.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    if !controller.trialFinalText.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("最终输出")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                            Text(controller.trialFinalText)
                                .font(.body)
                                .textSelection(.enabled)
                        }
                    }
                    if !controller.trialRawText.isEmpty, controller.trialRawText != controller.trialFinalText {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("识别原文")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Text(controller.trialRawText)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                        }
                    }
                    HStack(spacing: 12) {
                        Button {
                            onCopy(controller.trialFinalText.isEmpty ? controller.trialRawText : controller.trialFinalText)
                        } label: {
                            Label("复制", systemImage: "doc.on.doc")
                                .font(.caption.weight(.medium))
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                        Button {
                            onCorrect(controller.trialRawText.isEmpty ? controller.trialFinalText : controller.trialRawText)
                        } label: {
                            Label("纠正错词", systemImage: "wand.and.stars")
                                .font(.caption.weight(.medium))
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
                .padding(.vertical, 4)
            }
        } header: {
            Text("现场试麦")
        } footer: {
            Text("开启后台语音后，切到微信、备忘录等任意输入框调出「Voice Input」键盘即可边说边出字。")
        }
    }

    private var quickPreferencesSection: some View {
        Section("快捷调节") {
            Toggle(isOn: $controller.polishEnabled) {
                Label("本地 Qwen3 自动润色", systemImage: "sparkles")
            }
            Picker(selection: $controller.vadPreset) {
                ForEach(VADPausePreset.allCases) { preset in
                    Text(preset.title).tag(preset)
                }
            } label: {
                Label("断句停顿节奏", systemImage: "metronome")
            }
            Picker(selection: $controller.backgroundIdleTimeout) {
                ForEach(BackgroundIdleTimeout.allCases) { timeout in
                    Text(timeout.title).tag(timeout)
                }
            } label: {
                Label("静默自动关闭后台", systemImage: "timer")
            }
        }
    }

    private var statusDotColor: Color {
        switch controller.state {
        case .listening, .capturing:
            return Color(red: 0.88, green: 0.24, blue: 0.22)
        case .ready, .transcribing, .polishing, .preparing:
            return .primary
        case .error:
            return Color(red: 0.85, green: 0.48, blue: 0.12)
        case .inactive:
            return Color.secondary.opacity(0.45)
        }
    }

    private var heroIcon: String {
        switch controller.state {
        case .listening, .capturing: return "mic.fill"
        case .transcribing, .polishing: return "waveform"
        case .preparing: return "hourglass"
        case .error: return "exclamationmark.triangle.fill"
        case .ready: return "checkmark.circle.fill"
        case .inactive: return "mic.slash"
        }
    }

    private var heroSubtitle: String {
        if controller.sessionActive {
            return "\(controller.statusText) · 收起自动停听，静默 \(controller.backgroundIdleTimeout.shortLabel) 后自动关麦"
        }
        return "在外部 App 点击键盘「轻点唤醒」也可自动开启"
    }

    private var llmPillLabel: String {
        if controller.llmLoaded { return "Qwen3 常驻" }
        if controller.modelManager.llmStatus.isReady { return "Qwen3 待预热" }
        return "未下润色模型"
    }
}

// MARK: - Tab 2: Proofread & History Workbench

private struct ProofreadTab: View {
    @EnvironmentObject private var controller: IOSVoiceController
    let onCopy: (String) -> Void
    let onCorrect: (String) -> Void
    let onAddRule: () -> Void

    private var polishedCount: Int {
        controller.history.filter(\.usedLLM).count
    }

    var body: some View {
        NavigationStack {
            List {
                summarySection
                if controller.history.isEmpty {
                    Section {
                        VStack(spacing: 10) {
                            Image(systemName: "text.bubble")
                                .font(.largeTitle)
                                .foregroundStyle(.tertiary)
                            Text("暂无语音记录")
                                .font(.headline)
                            Text("试麦或在微信/备忘录里使用语音键盘说话后，每句原文与润色结果都会留在这里方便校对和添加纠偏热词。")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 24)
                    }
                } else {
                    Section("最近记录（点击可校对与纠偏）") {
                        ForEach(controller.history) { item in
                            ProofreadHistoryCard(
                                item: item,
                                onCopy: { onCopy(item.finalText) },
                                onCorrect: { onCorrect(item.rawASR) }
                            )
                        }
                    }
                }
            }
            .navigationTitle("记录与校对")
            .listStyle(.insetGrouped)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if !controller.history.isEmpty {
                        Button("清空", role: .destructive) {
                            controller.clearHistory()
                        }
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        onAddRule()
                    } label: {
                        Label("加纠偏词", systemImage: "plus")
                    }
                }
            }
        }
    }

    private var summarySection: some View {
        Section {
            HStack(spacing: 0) {
                MetricTile(value: "\(controller.history.count)", label: "最近记录")
                Divider().frame(height: 28)
                MetricTile(value: "\(polishedCount)", label: "Qwen3 润色")
                Divider().frame(height: 28)
                MetricTile(value: "\(controller.hotwordRuleCount)", label: "热词规则")
            }
            .padding(.vertical, 4)
        }
    }
}

private struct ProofreadHistoryCard: View {
    let item: VoiceHistoryItem
    let onCopy: () -> Void
    let onCorrect: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(item.createdAt, style: .time)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Spacer()
                StatusPill(label: item.usedLLM ? "Qwen3 已润色" : "原文直出")
            }

            Text(item.finalText)
                .font(.body)
                .textSelection(.enabled)

            if item.rawASR != item.finalText {
                VStack(alignment: .leading, spacing: 2) {
                    Text("识别原文")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.secondary)
                    Text(item.rawASR)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }

            HStack(spacing: 10) {
                Button(action: onCopy) {
                    Label("复制", systemImage: "doc.on.doc")
                        .font(.caption.weight(.medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button(action: onCorrect) {
                    Label("纠正错词", systemImage: "wand.and.stars")
                        .font(.caption.weight(.medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
        .padding(.vertical, 4)
    }
}

// MARK: - Tab 3: Settings & Models

private struct SettingsTab: View {
    @EnvironmentObject private var controller: IOSVoiceController
    @Binding var showLLMImporter: Bool
    @Binding var alertMessage: String?
    @State private var showKeyboardGuide = false
    @State private var showDiagnostics = false

    var body: some View {
        NavigationStack {
            List {
                ModelsSectionView(
                    modelManager: controller.modelManager,
                    showLLMImporter: $showLLMImporter,
                    alertMessage: $alertMessage
                )
                hotwordsSection
                keyboardSection
                diagnosticsSection
            }
            .navigationTitle("设置与模型")
            .listStyle(.insetGrouped)
        }
    }

    private var hotwordsSection: some View {
        Section {
            TextEditor(text: $controller.hotwordsText)
                .frame(minHeight: 110)
                .font(.callout.monospaced())
            HStack {
                Text("已生效 \(controller.hotwordRuleCount) 条规则")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("补全推荐词") {
                    controller.restoreRecommendedHotwords()
                }
                .font(.caption.weight(.medium))
            }
        } header: {
            Text("热词与纠偏词典")
        } footer: {
            Text("每行一条「错词 => 正确词」，识别与流式出字时实时生效（如：m克 => Mac、灵动导 => 灵动岛）。")
        }
    }

    private var keyboardSection: some View {
        Section("系统键盘启用") {
            DisclosureGroup("查看 3 步启用指引", isExpanded: $showKeyboardGuide) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("1. 打开系统「设置 › 通用 › 键盘 › 键盘 › 添加新键盘」")
                    Text("2. 勾选「Voice Input」")
                    Text("3. 点进「Voice Input」开启「允许完全访问」（用于跨进程共享语音结果与唤醒）")
                }
                .font(.footnote)
                .foregroundStyle(.secondary)
                .padding(.vertical, 4)
            }
            Button {
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    UIApplication.shared.open(url)
                }
            } label: {
                Label("前往系统设置", systemImage: "gear")
            }
        }
    }

    private var diagnosticsSection: some View {
        Section("性能与运行日志") {
            DisclosureGroup("查看内存、麦克风与运行日志", isExpanded: $showDiagnostics) {
                LabeledContent("当前麦克风") {
                    Text(controller.activeMicRoute)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                LabeledContent("内存占用 / 剩余额度") {
                    Text("\(controller.memoryFootprintMB) MB / 剩 \(controller.availableMemoryMB) MB")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(controller.availableMemoryMB < 350 ? .orange : .secondary)
                }
                LabeledContent("Qwen3 润色引擎") {
                    Text(controller.llmLoaded ? "已常驻内存" : "未加载")
                        .font(.caption)
                        .foregroundStyle(controller.llmLoaded ? .green : .secondary)
                }
                Button("刷新内存状态") {
                    controller.refreshMemoryStats()
                }
                .font(.caption)
                if !controller.runtimeLogs.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(Array(controller.runtimeLogs.prefix(20).enumerated()), id: \.offset) { _, line in
                            Text(line)
                                .font(.caption2.monospaced())
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
        }
    }
}

// MARK: - Shared Components

private struct ModelsSectionView: View {
    @ObservedObject var modelManager: IOSModelManager
    @Binding var showLLMImporter: Bool
    @Binding var alertMessage: String?

    var body: some View {
        Section {
            modelRow(kind: .asr, status: modelManager.asrStatus)
            if modelManager.isDownloading {
                ProgressView(value: modelManager.downloadProgress)
                Text(modelManager.downloadStatusLine)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if !modelManager.asrStatus.isReady {
                Button("从魔搭极速下载 SenseVoice（241 MB）") {
                    Task {
                        do { try await modelManager.downloadASRModel() }
                        catch { alertMessage = error.localizedDescription }
                    }
                }
                .disabled(modelManager.isDownloading)
            }

            modelRow(kind: .polishLLM, status: modelManager.llmStatus)
            if !modelManager.llmStatus.isReady {
                Button("从魔搭极速下载 Qwen3 润色模型（378 MB）") {
                    Task {
                        do { try await modelManager.downloadLLMModel() }
                        catch { alertMessage = error.localizedDescription }
                    }
                }
                .disabled(modelManager.isDownloading)
            }

            DisclosureGroup("高级：自定义润色模型源 / 本地导入") {
                TextField("Qwen3 下载 URL", text: $modelManager.llmDownloadURLString, axis: .vertical)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                TextField("SHA256（可选）", text: $modelManager.llmExpectedSHA256)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button("恢复魔搭默认源") {
                    modelManager.resetLLMToDefaultMirror()
                }
                Button("从「文件」导入本地 GGUF") { showLLMImporter = true }
            }
        } header: {
            Text("离线模型库")
        } footer: {
            Text(modelManager.storageScopeDescription)
        }
    }

    @ViewBuilder
    private func modelRow(kind: IOSModelKind, status: IOSModelStatus) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text(kind.displayName)
                    .font(.subheadline.weight(.semibold))
                Text(status.statusMessage)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if status.isReady {
                Button("删除", role: .destructive) {
                    try? modelManager.deleteModel(kind)
                }
                .font(.caption)
            }
        }
    }
}

private struct StatusPill: View {
    let label: String

    var body: some View {
        Text(label)
            .font(.caption2.weight(.medium))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Color.primary.opacity(0.06), in: Capsule())
    }
}

private struct InkButtonStyle: ButtonStyle {
    let prominent: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(prominent ? Color(UIColor.systemBackground) : Color.primary)
            .background(
                prominent ? Color.primary : Color.primary.opacity(0.08),
                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
            )
            .opacity(configuration.isPressed ? 0.78 : 1.0)
    }
}

private struct MetricTile: View {
    let value: String
    let label: String

    var body: some View {
        VStack(spacing: 2) {
            Text(value)
                .font(.title3.weight(.bold).monospacedDigit())
            Text(label)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
    }
}

private struct LevelMeter: View {
    let level: Float

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.10))
                Capsule()
                    .fill(Color.primary.opacity(0.82))
                    .frame(width: geo.size.width * CGFloat(min(1, max(0, level))))
            }
        }
        .frame(width: 78, height: 6)
    }
}

private struct HotwordCorrectionDraft: Identifiable {
    let id = UUID()
    let sampleText: String
}

private struct AddHotwordSheet: View {
    let sampleText: String
    let onSave: (_ wrong: String, _ correct: String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var wrongText = ""
    @State private var correctText = ""

    var body: some View {
        NavigationStack {
            Form {
                if !sampleText.isEmpty {
                    Section("参考识别原文（可长按复制错词）") {
                        Text(sampleText)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                }
                Section("新增热词纠偏规则") {
                    TextField("听错的词（例如：m克、灵动导）", text: $wrongText)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    TextField("正确写法（例如：Mac、灵动岛）", text: $correctText)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
            }
            .navigationTitle("纠正错词")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        onSave(wrongText, correctText)
                        dismiss()
                    }
                    .disabled(
                        wrongText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            || correctText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    )
                }
            }
        }
    }
}

private struct WakeSessionSheet: View {
    @EnvironmentObject private var controller: IOSVoiceController

    var body: some View {
        VStack(spacing: 18) {
            if controller.sessionActive {
                HStack(spacing: 6) {
                    Image(systemName: "arrow.up.left")
                        .font(.caption.weight(.bold))
                    Text("轻点屏幕左上角即可一键返回刚才的 App")
                        .font(.footnote.weight(.medium))
                    Spacer()
                }
                .foregroundStyle(.primary)
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }

            Spacer(minLength: 4)

            statusBadge

            VStack(spacing: 6) {
                Text(headline)
                    .font(.title3.weight(.bold))
                    .multilineTextAlignment(.center)
                Text(subtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }

            if controller.sessionActive {
                HStack(spacing: 10) {
                    Circle()
                        .fill(controller.isActivelyListening
                            ? Color(red: 0.88, green: 0.24, blue: 0.22)
                            : Color.primary.opacity(0.6))
                        .frame(width: 7, height: 7)
                    LevelMeter(level: controller.audioLevel)
                    Text(controller.llmLoaded ? "双模型已就绪" : "润色预热中…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(Color.primary.opacity(0.06), in: Capsule())
            }

            Spacer(minLength: 4)

            HStack(spacing: 12) {
                if controller.state == .error {
                    Button("重试唤醒") {
                        Task { await controller.activateSession(beginListening: true) }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 9)
                    .buttonStyle(InkButtonStyle(prominent: true))
                }
                Button(controller.sessionActive ? "停留在主页面" : "关闭") {
                    controller.isWakeSheetPresented = false
                }
                .font(.subheadline.weight(.medium))
                .padding(.horizontal, 16)
                .padding(.vertical, 9)
                .buttonStyle(InkButtonStyle(prominent: false))
                if controller.sessionActive {
                    Button("停止后台") {
                        controller.stopSession()
                        controller.isWakeSheetPresented = false
                    }
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                }
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 18)
    }

    @ViewBuilder
    private var statusBadge: some View {
        switch controller.state {
        case .preparing:
            ProgressView()
                .controlSize(.regular)
                .frame(width: 52, height: 52)
                .background(Color.primary.opacity(0.06), in: Circle())
        case .error:
            Image(systemName: "exclamationmark.triangle")
                .font(.title2.weight(.medium))
                .foregroundStyle(.primary)
                .frame(width: 52, height: 52)
                .background(Color.primary.opacity(0.06), in: Circle())
        default:
            Image(systemName: controller.sessionActive ? "checkmark" : "bolt")
                .font(.title2.weight(.semibold))
                .foregroundStyle(controller.sessionActive ? Color(UIColor.systemBackground) : Color.primary)
                .frame(width: 52, height: 52)
                .background(
                    controller.sessionActive ? Color.primary : Color.primary.opacity(0.08),
                    in: Circle()
                )
        }
    }

    private var headline: String {
        switch controller.state {
        case .preparing:
            return "正在唤醒离线语音引擎…"
        case .error:
            return "唤醒未能完成"
        default:
            return controller.sessionActive ? "后台语音已开启，可以直接说话" : "准备开启后台语音"
        }
    }

    private var subtitle: String {
        switch controller.state {
        case .preparing:
            return "正在后台加载 SenseVoice 并启动麦克风，约需 1 秒"
        case .error:
            return controller.errorMessage ?? "请检查麦克风权限或确认离线模型已下载"
        default:
            if controller.sessionActive {
                return "已自动进入聆听状态，切回刚才的 App 即可直接说话输入"
            }
            return "保持后台语音会话开启后，即可在任意 App 中使用语音键盘"
        }
    }
}
