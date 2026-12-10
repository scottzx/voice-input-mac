import SwiftUI
import UIKit
import UniformTypeIdentifiers
import VoiceInputShared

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
                alertMessage: $alertMessage,
                onAddRule: { hotwordDraft = HotwordCorrectionDraft(sampleText: "") }
            )
            .tabItem {
                Label("设置", systemImage: "slider.horizontal.3")
            }
            .tag(AppTab.settings)
        }
        .tint(YiJieTheme.accent)
        .overlay(alignment: .top) {
            if let toast = copiedToastText {
                Text(toast)
                    .font(YiJieTheme.Typography.captionSemibold)
                    .foregroundStyle(YiJieTheme.textPrimary)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(YiJieTheme.toastBg, in: Capsule())
                    .overlay(Capsule().strokeBorder(YiJieTheme.goldBorder, lineWidth: 1))
                    .shadow(color: YiJieTheme.softShadow, radius: 12, y: 6)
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
        .onChange(of: controller.wokenFromKeyboard) { woken in
            if woken {
                selectedTab = .voice
            }
        }
        .sheet(item: $hotwordDraft) { draft in
            AddHotwordSheet(sampleText: draft.sampleText) { wrong, correct in
                controller.addHotwordRule(wrong: wrong, correct: correct)
                showToast("已加入热词：\(wrong) → \(correct)")
            }
            .presentationDetents(draft.sampleText.isEmpty ? [.height(340), .medium] : [.medium, .large])
            .presentationDragIndicator(.visible)
            .presentationBackground(YiJieTheme.canvas)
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
    let onGoModels: () -> Void

    var body: some View {
        NavigationStack {
            List {
                heroCardSection
                trialSection
                quickPreferencesSection
            }
            .navigationTitle("语音输入")
            .navigationBarTitleDisplayMode(.inline)
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .yiJieCompactTopListMargin()
            .yiJieNavigationBarBackground()
            .background(YiJieTheme.canvas)
        }
    }

    private var heroCardSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 12) {
                    ZStack {
                        Circle()
                            .fill(YiJieTheme.heroBadgeBg)
                            .frame(width: 46, height: 46)
                            .overlay(Circle().strokeBorder(YiJieTheme.heroBorder, lineWidth: 1))
                        YiJieSeedMark(size: 30)
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Circle()
                                .fill(statusDotColor)
                                .frame(width: 7, height: 7)
                            Text(controller.sessionActive ? "后台语音已开启" : "后台语音未开启")
                                .font(YiJieTheme.Typography.title)
                                .foregroundStyle(YiJieTheme.textPrimary)
                        }
                        Text(heroSubtitle)
                            .font(YiJieTheme.Typography.caption)
                            .foregroundStyle(YiJieTheme.textBody)
                    }
                    Spacer()
                }

                if controller.wokenFromKeyboard, controller.sessionActive {
                    HStack(spacing: 6) {
                        Image(systemName: "arrow.up.left")
                            .font(YiJieTheme.Typography.pill)
                        Text("已唤醒，点左上角即可返回刚才的 App 直接说话")
                            .font(YiJieTheme.Typography.captionMedium)
                        Spacer()
                    }
                    .foregroundStyle(YiJieTheme.heroBannerFg)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(YiJieTheme.heroBannerBg, in: RoundedRectangle(cornerRadius: YiJieTheme.Radius.control, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: YiJieTheme.Radius.control, style: .continuous)
                            .strokeBorder(YiJieTheme.heroBorder, lineWidth: 0.75)
                    )
                }

                if let error = controller.errorMessage {
                    Text(error)
                        .font(YiJieTheme.Typography.caption)
                        .foregroundStyle(YiJieTheme.recording)
                }

                HStack(spacing: 6) {
                    StatusPill(
                        label: controller.modelManager.asrStatus.isReady ? "SenseVoice 就绪" : "缺识别模型",
                        tone: .hero
                    )
                    StatusPill(label: llmPillLabel, tone: .hero)
                    if controller.memoryFootprintMB > 0 {
                        StatusPill(label: "\(controller.memoryFootprintMB) MB", tone: .hero)
                    }
                }

                if !controller.modelManager.asrStatus.isReady {
                    Button {
                        onGoModels()
                    } label: {
                        Label("前往「设置」下载离线模型", systemImage: "arrow.down.circle")
                            .font(YiJieTheme.Typography.secondarySemibold)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                    }
                    .buttonStyle(YiJieHeroButtonStyle(prominent: true))
                } else {
                    Button {
                        controller.toggleSession()
                    } label: {
                        Label(
                            controller.sessionActive ? "停止后台语音会话" : "开启后台语音会话",
                            systemImage: controller.sessionActive ? "stop.fill" : "waveform"
                        )
                        .font(YiJieTheme.Typography.secondarySemibold)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                    }
                    .buttonStyle(YiJieHeroButtonStyle(prominent: !controller.sessionActive))
                }
            }
            .padding(.vertical, 8)
            .listRowBackground(
                RoundedRectangle(cornerRadius: YiJieTheme.Radius.card, style: .continuous)
                    .fill(YiJieTheme.heroSurface)
                    .overlay(
                        RoundedRectangle(cornerRadius: YiJieTheme.Radius.card, style: .continuous)
                            .strokeBorder(YiJieTheme.heroBorder, lineWidth: 0.9)
                    )
            )
            .listRowSeparator(.hidden)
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
                                .fill(YiJieTheme.recording)
                                .frame(width: 7, height: 7)
                        } else {
                            Image(systemName: "mic.fill")
                                .font(YiJieTheme.Typography.captionSemibold)
                        }
                        Text(controller.isActivelyListening ? "结束试麦" : "开始试麦")
                            .font(YiJieTheme.Typography.secondarySemibold)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 9)
                }
                .buttonStyle(YiJieSurfaceButtonStyle(prominent: !controller.isActivelyListening))

                Spacer()

                VStack(alignment: .trailing, spacing: 4) {
                    LevelMeter(level: controller.audioLevel)
                    Text(controller.activeMicRoute)
                        .font(YiJieTheme.Typography.pill)
                        .foregroundStyle(YiJieTheme.textMuted)
                        .lineLimit(1)
                }
            }
            .padding(.vertical, 2)
            .listRowBackground(YiJieTheme.surface)
            .listRowSeparatorTint(YiJieTheme.hairline)

            if !controller.trialFinalText.isEmpty || !controller.trialRawText.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    if !controller.trialFinalText.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("最终输出")
                                .font(YiJieTheme.Typography.captionSemibold)
                                .foregroundStyle(YiJieTheme.textMuted)
                            Text(controller.trialFinalText)
                                .font(YiJieTheme.Typography.body)
                                .foregroundStyle(YiJieTheme.textPrimary)
                                .lineLimit(nil)
                                .fixedSize(horizontal: false, vertical: true)
                                .textSelection(.enabled)
                        }
                    }
                    if !controller.trialRawText.isEmpty, controller.trialRawText != controller.trialFinalText {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("识别原文")
                                .font(YiJieTheme.Typography.captionSemibold)
                                .foregroundStyle(YiJieTheme.goldInk)
                            Text(controller.trialRawText)
                                .font(YiJieTheme.Typography.secondary)
                                .foregroundStyle(YiJieTheme.textBody)
                                .lineLimit(nil)
                                .fixedSize(horizontal: false, vertical: true)
                                .textSelection(.enabled)
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(YiJieTheme.goldSoft, in: RoundedRectangle(cornerRadius: YiJieTheme.Radius.control, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: YiJieTheme.Radius.control, style: .continuous)
                                .strokeBorder(YiJieTheme.goldBorder, lineWidth: 1)
                        )
                    }
                }
                .padding(.vertical, 4)
                .listRowBackground(YiJieTheme.surface)
                .listRowSeparatorTint(YiJieTheme.hairline)
            }
        } header: {
            Text("现场试麦")
                .font(YiJieTheme.Typography.captionMedium)
                .foregroundStyle(YiJieTheme.textMuted)
        } footer: {
            Text("开启后台语音后，切到微信、备忘录等任意输入框调出「Voice Input」键盘即可边说边出字。")
                .font(YiJieTheme.Typography.caption)
                .foregroundStyle(YiJieTheme.textMuted)
        }
    }

    private var quickPreferencesSection: some View {
        Section {
            Toggle(isOn: $controller.polishEnabled) {
                Label("本地 Qwen3 自动润色", systemImage: "sparkles")
                    .font(YiJieTheme.Typography.body)
                    .foregroundStyle(YiJieTheme.textPrimary)
            }
            .tint(YiJieTheme.emeraldMid)
            .listRowBackground(YiJieTheme.surface)
            .listRowSeparatorTint(YiJieTheme.hairline)

            Picker(selection: $controller.vadSensitivity) {
                ForEach(VADSensitivityPreset.allCases) { preset in
                    Text(preset.title).tag(preset)
                }
            } label: {
                Label("收音灵敏度", systemImage: "waveform.and.mic")
                    .font(YiJieTheme.Typography.body)
                    .foregroundStyle(YiJieTheme.textPrimary)
            }
            .listRowBackground(YiJieTheme.surface)
            .listRowSeparatorTint(YiJieTheme.hairline)

            Picker(selection: $controller.vadPreset) {
                ForEach(VADPausePreset.allCases) { preset in
                    Text(preset.title).tag(preset)
                }
            } label: {
                Label("断句停顿节奏", systemImage: "metronome")
                    .font(YiJieTheme.Typography.body)
                    .foregroundStyle(YiJieTheme.textPrimary)
            }
            .listRowBackground(YiJieTheme.surface)
            .listRowSeparatorTint(YiJieTheme.hairline)

            Picker(selection: $controller.backgroundIdleTimeout) {
                ForEach(BackgroundIdleTimeout.allCases) { timeout in
                    Text(timeout.title).tag(timeout)
                }
            } label: {
                Label("静默自动关闭后台", systemImage: "timer")
                    .font(YiJieTheme.Typography.body)
                    .foregroundStyle(YiJieTheme.textPrimary)
            }
            .listRowBackground(YiJieTheme.surface)
            .listRowSeparatorTint(YiJieTheme.hairline)
        } header: {
            Text("快捷调节")
                .font(YiJieTheme.Typography.captionMedium)
                .foregroundStyle(YiJieTheme.textMuted)
        }
    }

    private var statusDotColor: Color {
        switch controller.state {
        case .listening, .capturing:
            return YiJieTheme.recording
        case .ready, .transcribing, .polishing, .preparing:
            return YiJieTheme.success
        case .error:
            return YiJieTheme.warning
        case .inactive:
            return YiJieTheme.textMuted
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
                                .foregroundStyle(YiJieTheme.textMuted.opacity(0.6))
                            Text("暂无语音记录")
                                .font(YiJieTheme.Typography.title)
                                .foregroundStyle(YiJieTheme.textPrimary)
                            Text("试麦或在微信/备忘录里使用语音键盘说话后，每句原文与润色结果都会留在这里方便校对和添加纠偏热词。")
                                .font(YiJieTheme.Typography.caption)
                                .foregroundStyle(YiJieTheme.textMuted)
                                .multilineTextAlignment(.center)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 24)
                        .listRowBackground(YiJieTheme.surface)
                    }
                } else {
                    Section {
                        ForEach(controller.history) { item in
                            ProofreadHistoryCard(
                                item: item,
                                onCopy: { onCopy(item.finalText) },
                                onCorrect: { onCorrect(item.rawASR) }
                            )
                            .listRowBackground(YiJieTheme.surface)
                            .listRowSeparatorTint(YiJieTheme.hairline)
                        }
                    } header: {
                        Text("最近记录（点击可校对与纠偏）")
                            .font(YiJieTheme.Typography.captionMedium)
                            .foregroundStyle(YiJieTheme.textMuted)
                    }
                }
            }
            .navigationTitle("记录与校对")
            .navigationBarTitleDisplayMode(.inline)
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .yiJieCompactTopListMargin()
            .yiJieNavigationBarBackground()
            .background(YiJieTheme.canvas)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if !controller.history.isEmpty {
                        Button("清空", role: .destructive) {
                            controller.clearHistory()
                        }
                        .foregroundStyle(YiJieTheme.destructive)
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
                Rectangle().fill(YiJieTheme.hairline).frame(width: 1, height: 28)
                MetricTile(value: "\(polishedCount)", label: "Qwen3 润色")
                Rectangle().fill(YiJieTheme.hairline).frame(width: 1, height: 28)
                MetricTile(value: "\(controller.hotwordRuleCount)", label: "热词规则")
            }
            .padding(.vertical, 4)
            .listRowBackground(YiJieTheme.surface)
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
                    .font(YiJieTheme.Typography.pill)
                    .foregroundStyle(YiJieTheme.textMuted)
                Spacer()
                StatusPill(
                    label: item.usedLLM ? "Qwen3 已润色" : "原文直出",
                    tone: item.usedLLM ? .emerald : .neutral
                )
            }

            Text(item.finalText)
                .font(YiJieTheme.Typography.body)
                .foregroundStyle(YiJieTheme.textPrimary)
                .textSelection(.enabled)

            if item.rawASR != item.finalText {
                VStack(alignment: .leading, spacing: 2) {
                    Text("识别原文")
                        .font(YiJieTheme.Typography.captionSemibold)
                        .foregroundStyle(YiJieTheme.goldInk)
                    Text(item.rawASR)
                        .font(YiJieTheme.Typography.secondary)
                        .foregroundStyle(YiJieTheme.textBody)
                        .textSelection(.enabled)
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(YiJieTheme.goldSoft, in: RoundedRectangle(cornerRadius: YiJieTheme.Radius.control, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: YiJieTheme.Radius.control, style: .continuous)
                        .strokeBorder(YiJieTheme.goldBorder, lineWidth: 1)
                )
            }

            HStack(spacing: 10) {
                Button(action: onCopy) {
                    Label("复制", systemImage: "doc.on.doc")
                        .font(YiJieTheme.Typography.captionMedium)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                }
                .buttonStyle(YiJieSecondaryChipStyle())

                Button(action: onCorrect) {
                    Label("纠正错词", systemImage: "wand.and.stars")
                        .font(YiJieTheme.Typography.captionMedium)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                }
                .buttonStyle(YiJieSecondaryChipStyle())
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
    let onAddRule: () -> Void
    @State private var showKeyboardGuide = false
    @State private var showDiagnostics = false

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                List {
                    ModelsSectionView(
                        modelManager: controller.modelManager,
                        showLLMImporter: $showLLMImporter,
                        alertMessage: $alertMessage,
                        onAdvancedOpened: {
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                                withAnimation(.easeInOut(duration: 0.25)) {
                                    proxy.scrollTo("llm-url", anchor: .top)
                                }
                            }
                        }
                    )
                    hotwordsSection
                    keyboardSection
                    diagnosticsSection
                }
                .navigationTitle("设置与模型")
                .navigationBarTitleDisplayMode(.inline)
                .listStyle(.insetGrouped)
                .scrollContentBackground(.hidden)
                .yiJieNavigationBarBackground()
                .background(YiJieTheme.canvas)
            }
        }
    }

    private var hotwordsSection: some View {
        Section {
            ForEach(HotwordPresetCategory.allCases) { category in
                Toggle(isOn: Binding(
                    get: { controller.enabledBuiltInHotwordCategories.contains(category) },
                    set: { controller.toggleBuiltInHotwordCategory(category, enabled: $0) }
                )) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(category.displayName)（\(category.rules.count) 条）")
                            .font(YiJieTheme.Typography.bodyMedium)
                            .foregroundStyle(YiJieTheme.textPrimary)
                        Text(category.subtitle)
                            .font(YiJieTheme.Typography.caption)
                            .foregroundStyle(YiJieTheme.textMuted)
                            .lineLimit(2)
                    }
                }
                .tint(YiJieTheme.accent)
                .listRowBackground(YiJieTheme.surface)
                .listRowSeparatorTint(YiJieTheme.hairline)
            }

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("个人自定义词库（\(controller.customHotwordCount) 条）")
                        .font(YiJieTheme.Typography.captionSemibold)
                        .foregroundStyle(YiJieTheme.textBody)
                    Spacer()
                    Button {
                        onAddRule()
                    } label: {
                        Label("快捷添加", systemImage: "plus")
                            .font(YiJieTheme.Typography.captionSemibold)
                    }
                    .foregroundStyle(YiJieTheme.accent)
                }

                TextEditor(text: $controller.hotwordsText)
                    .scrollContentBackground(.hidden)
                    .padding(6)
                    .frame(minHeight: 96)
                    .font(YiJieTheme.Typography.mono)
                    .foregroundStyle(YiJieTheme.textPrimary)
                    .background(YiJieTheme.canvas, in: RoundedRectangle(cornerRadius: YiJieTheme.Radius.control, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: YiJieTheme.Radius.control, style: .continuous)
                            .strokeBorder(YiJieTheme.borderStrong, lineWidth: 1)
                    )
            }
            .padding(.vertical, 2)
            .listRowBackground(YiJieTheme.surface)
            .listRowSeparatorTint(YiJieTheme.hairline)

            HStack {
                Text("共生效 \(controller.hotwordRuleCount) 条（内置 \(controller.builtInHotwordCount) + 自定义 \(controller.customHotwordCount)）")
                    .font(YiJieTheme.Typography.caption)
                    .foregroundStyle(YiJieTheme.textMuted)
                Spacer()
                if controller.enabledBuiltInHotwordCategories.count < HotwordPresetCategory.allCases.count {
                    Button("全开内置词") {
                        controller.enableAllBuiltInHotwords()
                    }
                    .font(YiJieTheme.Typography.captionSemibold)
                    .foregroundStyle(YiJieTheme.accent)
                }
            }
            .listRowBackground(YiJieTheme.surface)
            .listRowSeparatorTint(YiJieTheme.hairline)
        } header: {
            Text("识别后热词替换")
                .font(YiJieTheme.Typography.captionMedium)
                .foregroundStyle(YiJieTheme.textMuted)
        } footer: {
            Text("识别出字后按最长词优先确定性替换（不开润色也生效）。每行一条「错词 -> 正确词」，个人规则优先级高于内置词库。")
                .font(YiJieTheme.Typography.caption)
                .foregroundStyle(YiJieTheme.textMuted)
        }
    }

    private var keyboardSection: some View {
        Section {
            DisclosureGroup("查看 3 步启用指引", isExpanded: $showKeyboardGuide) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("1. 打开系统「设置 › 通用 › 键盘 › 键盘 › 添加新键盘」")
                    Text("2. 勾选「Voice Input」")
                    Text("3. 点进「Voice Input」开启「允许完全访问」（用于跨进程共享语音结果与唤醒）")
                }
                .font(YiJieTheme.Typography.secondary)
                .foregroundStyle(YiJieTheme.textBody)
                .padding(.vertical, 4)
            }
            .font(YiJieTheme.Typography.body)
            .foregroundStyle(YiJieTheme.textPrimary)
            .listRowBackground(YiJieTheme.surface)
            .listRowSeparatorTint(YiJieTheme.hairline)

            Button {
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    UIApplication.shared.open(url)
                }
            } label: {
                Label("前往系统设置", systemImage: "gear")
                    .font(YiJieTheme.Typography.body)
                    .foregroundStyle(YiJieTheme.accent)
            }
            .listRowBackground(YiJieTheme.surface)
            .listRowSeparatorTint(YiJieTheme.hairline)
        } header: {
            Text("系统键盘启用")
                .font(YiJieTheme.Typography.captionMedium)
                .foregroundStyle(YiJieTheme.textMuted)
        }
    }

    private var diagnosticsSection: some View {
        Section {
            DisclosureGroup("查看内存、麦克风与运行日志", isExpanded: $showDiagnostics) {
                LabeledContent("人声检测引擎") {
                    Text(controller.vadBackendName)
                        .font(YiJieTheme.Typography.caption)
                        .foregroundStyle(YiJieTheme.textMuted)
                }
                LabeledContent("当前麦克风") {
                    Text(controller.activeMicRoute)
                        .font(YiJieTheme.Typography.caption)
                        .foregroundStyle(YiJieTheme.textMuted)
                }
                LabeledContent("内存占用 / 剩余额度") {
                    Text("\(controller.memoryFootprintMB) MB / 剩 \(controller.availableMemoryMB) MB")
                        .font(YiJieTheme.Typography.caption.monospacedDigit())
                        .foregroundStyle(controller.availableMemoryMB < 350 ? YiJieTheme.warning : YiJieTheme.textMuted)
                }
                LabeledContent("Qwen3 润色引擎") {
                    Text(controller.llmLoaded ? "已常驻内存" : "未加载")
                        .font(YiJieTheme.Typography.caption)
                        .foregroundStyle(controller.llmLoaded ? YiJieTheme.success : YiJieTheme.textMuted)
                }
                Button("刷新内存状态") {
                    controller.refreshMemoryStats()
                }
                .font(YiJieTheme.Typography.captionMedium)
                .foregroundStyle(YiJieTheme.accent)
                if !controller.runtimeLogs.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(Array(controller.runtimeLogs.prefix(20).enumerated()), id: \.offset) { _, line in
                            Text(line)
                                .font(YiJieTheme.Typography.monoCaption)
                                .foregroundStyle(YiJieTheme.textMuted)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
            .font(YiJieTheme.Typography.body)
            .foregroundStyle(YiJieTheme.textPrimary)
            .listRowBackground(YiJieTheme.surface)
            .listRowSeparatorTint(YiJieTheme.hairline)
        } header: {
            Text("性能与运行日志")
                .font(YiJieTheme.Typography.captionMedium)
                .foregroundStyle(YiJieTheme.textMuted)
        }
    }
}

// MARK: - Shared Components

private struct ModelsSectionView: View {
    @ObservedObject var modelManager: IOSModelManager
    @Binding var showLLMImporter: Bool
    @Binding var alertMessage: String?
    var onAdvancedOpened: () -> Void = {}
    @State private var showAdvanced = false
    @State private var didAutoScrollAdvanced = false

    var body: some View {
        Section {
            modelRow(kind: .asr, status: modelManager.asrStatus)
                .listRowBackground(YiJieTheme.surface)
                .listRowSeparatorTint(YiJieTheme.hairline)

            if modelManager.isDownloading {
                ProgressView(value: modelManager.downloadProgress)
                    .tint(YiJieTheme.accent)
                    .listRowBackground(YiJieTheme.surface)
                Text(modelManager.downloadStatusLine)
                    .font(YiJieTheme.Typography.caption)
                    .foregroundStyle(YiJieTheme.textMuted)
                    .listRowBackground(YiJieTheme.surface)
            }
            if !modelManager.asrStatus.isReady {
                Button("从魔搭极速下载 SenseVoice（241 MB）") {
                    Task {
                        do { try await modelManager.downloadASRModel() }
                        catch { alertMessage = error.localizedDescription }
                    }
                }
                .font(YiJieTheme.Typography.body)
                .foregroundStyle(YiJieTheme.accent)
                .disabled(modelManager.isDownloading)
                .listRowBackground(YiJieTheme.surface)
                .listRowSeparatorTint(YiJieTheme.hairline)
            }

            modelRow(kind: .polishLLM, status: modelManager.llmStatus)
                .listRowBackground(YiJieTheme.surface)
                .listRowSeparatorTint(YiJieTheme.hairline)

            if !modelManager.llmStatus.isReady {
                Button("从魔搭极速下载 Qwen3 润色模型（378 MB）") {
                    Task {
                        do { try await modelManager.downloadLLMModel() }
                        catch { alertMessage = error.localizedDescription }
                    }
                }
                .font(YiJieTheme.Typography.body)
                .foregroundStyle(YiJieTheme.accent)
                .disabled(modelManager.isDownloading)
                .listRowBackground(YiJieTheme.surface)
                .listRowSeparatorTint(YiJieTheme.hairline)
            }

            Button {
                withAnimation(.easeInOut(duration: 0.2)) {
                    showAdvanced.toggle()
                }
            } label: {
                HStack {
                    Text("高级：自定义润色模型源 / 本地导入")
                        .font(YiJieTheme.Typography.body)
                        .foregroundStyle(YiJieTheme.textPrimary)
                    Spacer()
                    Image(systemName: showAdvanced ? "chevron.down" : "chevron.right")
                        .font(YiJieTheme.Typography.captionSemibold)
                        .foregroundStyle(YiJieTheme.textMuted)
                }
            }
            .listRowBackground(YiJieTheme.surface)
            .listRowSeparatorTint(YiJieTheme.hairline)

            if showAdvanced {
                TextField("Qwen3 下载 URL", text: $modelManager.llmDownloadURLString, axis: .vertical)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .foregroundStyle(YiJieTheme.textPrimary)
                    .listRowBackground(YiJieTheme.surface)
                    .listRowSeparatorTint(YiJieTheme.hairline)
                    .id("llm-url")
                TextField("SHA256（可选）", text: $modelManager.llmExpectedSHA256)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .foregroundStyle(YiJieTheme.textPrimary)
                    .listRowBackground(YiJieTheme.surface)
                    .listRowSeparatorTint(YiJieTheme.hairline)
                Button("恢复魔搭默认源") {
                    modelManager.resetLLMToDefaultMirror()
                }
                .foregroundStyle(YiJieTheme.accent)
                .listRowBackground(YiJieTheme.surface)
                .listRowSeparatorTint(YiJieTheme.hairline)
                Button("从「文件」导入本地 GGUF") { showLLMImporter = true }
                    .foregroundStyle(YiJieTheme.accent)
                    .listRowBackground(YiJieTheme.surface)
                    .listRowSeparatorTint(YiJieTheme.hairline)
            }
        } header: {
            Text("离线模型库")
                .font(YiJieTheme.Typography.captionMedium)
                .foregroundStyle(YiJieTheme.textMuted)
        } footer: {
            Text(modelManager.storageScopeDescription)
                .font(YiJieTheme.Typography.caption)
                .foregroundStyle(YiJieTheme.textMuted)
        }
        .onChange(of: showAdvanced) { open in
            if open { onAdvancedOpened() }
        }
        .onAppear {
            guard showAdvanced, !didAutoScrollAdvanced else { return }
            didAutoScrollAdvanced = true
            onAdvancedOpened()
        }
    }

    @ViewBuilder
    private func modelRow(kind: IOSModelKind, status: IOSModelStatus) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text(kind.displayName)
                    .font(YiJieTheme.Typography.bodySemibold)
                    .foregroundStyle(YiJieTheme.textPrimary)
                Text(status.statusMessage)
                    .font(YiJieTheme.Typography.caption)
                    .foregroundStyle(status.isReady ? YiJieTheme.success : YiJieTheme.textMuted)
            }
            Spacer()
            if status.isReady {
                Button("删除", role: .destructive) {
                    try? modelManager.deleteModel(kind)
                }
                .font(YiJieTheme.Typography.captionMedium)
                .foregroundStyle(YiJieTheme.destructive)
            }
        }
    }
}

private enum StatusPillTone {
    case hero
    case emerald
    case neutral
}

private struct StatusPill: View {
    let label: String
    var tone: StatusPillTone = .neutral

    var body: some View {
        Text(label)
            .font(YiJieTheme.Typography.pill)
            .foregroundStyle(fgColor)
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(bgColor, in: Capsule())
            .overlay(Capsule().strokeBorder(borderColor, lineWidth: 0.75))
    }

    private var fgColor: Color {
        switch tone {
        case .hero: return YiJieTheme.heroPillFg
        case .emerald: return YiJieTheme.success
        case .neutral: return YiJieTheme.textMuted
        }
    }

    private var bgColor: Color {
        switch tone {
        case .hero: return YiJieTheme.heroPillBg
        case .emerald: return YiJieTheme.emeraldSoft
        case .neutral: return YiJieTheme.canvasAlt
        }
    }

    private var borderColor: Color {
        switch tone {
        case .hero: return YiJieTheme.heroPillBorder
        case .emerald: return YiJieTheme.emeraldLine
        case .neutral: return YiJieTheme.hairline
        }
    }
}

/// Adaptive Hero CTA button:
/// - Light mode: warm champagne-gold fill + dark ink (no heavy forest-green block)
/// - Dark mode: official 118° champagne-gold gradient on deep forest-green card
private struct YiJieHeroButtonStyle: ButtonStyle {
    let prominent: Bool
    @Environment(\.colorScheme) private var colorScheme

    func makeBody(configuration: Configuration) -> some View {
        let isDark = colorScheme == .dark
        configuration.label
            .foregroundStyle(prominent ? YiJieTheme.emeraldDeep : YiJieTheme.textPrimary)
            .background {
                if prominent {
                    RoundedRectangle(cornerRadius: YiJieTheme.Radius.button, style: .continuous)
                        .fill(isDark ? YiJieTheme.goldGradDark : YiJieTheme.goldGradLight)
                        .overlay(
                            RoundedRectangle(cornerRadius: YiJieTheme.Radius.button, style: .continuous)
                                .strokeBorder(isDark ? Color.clear : YiJieTheme.goldBorder, lineWidth: 1)
                        )
                } else {
                    RoundedRectangle(cornerRadius: YiJieTheme.Radius.button, style: .continuous)
                        .fill(isDark ? YiJieTheme.emerald.opacity(0.45) : YiJieTheme.canvasAlt)
                        .overlay(
                            RoundedRectangle(cornerRadius: YiJieTheme.Radius.button, style: .continuous)
                                .strokeBorder(isDark ? YiJieTheme.goldLineDark : YiJieTheme.borderStrong, lineWidth: 1)
                        )
                }
            }
            .opacity(configuration.isPressed ? 0.80 : 1.0)
    }
}

/// Surface button for light/dark cards (e.g. trial dictation button).
private struct YiJieSurfaceButtonStyle: ButtonStyle {
    let prominent: Bool
    @Environment(\.colorScheme) private var colorScheme

    func makeBody(configuration: Configuration) -> some View {
        let isDark = colorScheme == .dark
        configuration.label
            .foregroundStyle(prominent ? YiJieTheme.emeraldDeep : YiJieTheme.textPrimary)
            .background {
                if prominent {
                    RoundedRectangle(cornerRadius: YiJieTheme.Radius.button, style: .continuous)
                        .fill(isDark ? YiJieTheme.goldGradDark : YiJieTheme.goldGradLight)
                        .overlay(
                            RoundedRectangle(cornerRadius: YiJieTheme.Radius.button, style: .continuous)
                                .strokeBorder(isDark ? Color.clear : YiJieTheme.goldBorder, lineWidth: 1)
                        )
                } else {
                    RoundedRectangle(cornerRadius: YiJieTheme.Radius.button, style: .continuous)
                        .fill(YiJieTheme.surface)
                        .overlay(
                            RoundedRectangle(cornerRadius: YiJieTheme.Radius.button, style: .continuous)
                                .strokeBorder(YiJieTheme.borderStrong, lineWidth: 1)
                        )
                }
            }
            .opacity(configuration.isPressed ? 0.80 : 1.0)
    }
}

/// Secondary compact action chip (Copy / Correct) with YiJie surface + borderStrong.
private struct YiJieSecondaryChipStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(YiJieTheme.textPrimary)
            .background(YiJieTheme.canvas, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(YiJieTheme.borderStrong, lineWidth: 1)
            )
            .opacity(configuration.isPressed ? 0.72 : 1.0)
    }
}

private struct MetricTile: View {
    let value: String
    let label: String

    var body: some View {
        VStack(spacing: 2) {
            Text(value)
                .font(YiJieTheme.Typography.metric)
                .foregroundStyle(YiJieTheme.textPrimary)
            Text(label)
                .font(YiJieTheme.Typography.pill)
                .foregroundStyle(YiJieTheme.textMuted)
        }
        .frame(maxWidth: .infinity)
    }
}

private struct LevelMeter: View {
    let level: Float

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(YiJieTheme.emeraldSoft)
                Capsule()
                    .fill(YiJieTheme.accent)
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
                    Section {
                        Text(sampleText)
                            .font(.subheadline)
                            .foregroundStyle(YiJieTheme.textBody)
                            .textSelection(.enabled)
                            .listRowBackground(YiJieTheme.goldSoft)
                    } header: {
                        Text("参考识别原文（可长按复制错词）")
                            .foregroundStyle(YiJieTheme.textMuted)
                    }
                }
                Section {
                    TextField(
                        "",
                        text: $wrongText,
                        prompt: Text("听错的词（例如：m克、灵动导）").foregroundColor(YiJieTheme.textMuted)
                    )
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .listRowBackground(YiJieTheme.surface)
                    TextField(
                        "",
                        text: $correctText,
                        prompt: Text("正确写法（例如：Mac、灵动岛）").foregroundColor(YiJieTheme.textMuted)
                    )
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .listRowBackground(YiJieTheme.surface)
                } header: {
                    Text("新增热词纠偏规则")
                        .foregroundStyle(YiJieTheme.textMuted)
                }
            }
            .scrollContentBackground(.hidden)
            .background(YiJieTheme.canvas)
            .navigationTitle("纠正错词")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                        .foregroundStyle(YiJieTheme.textMuted)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        onSave(wrongText, correctText)
                        dismiss()
                    }
                    .fontWeight(.semibold)
                    .foregroundStyle(YiJieTheme.accent)
                    .disabled(
                        wrongText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            || correctText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    )
                }
            }
        }
    }
}

private extension View {
    /// Removes the extra ~35pt insetGrouped phantom header gap on tabs whose first Section has no header,
    /// matching the crisp top spacing of the Settings tab.
    @ViewBuilder
    func yiJieCompactTopListMargin() -> some View {
        if #available(iOS 17.0, *) {
            contentMargins(.top, 12, for: .scrollContent)
        } else {
            self
        }
    }

    func yiJieNavigationBarBackground() -> some View {
        toolbarBackground(YiJieTheme.canvas, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
    }
}
