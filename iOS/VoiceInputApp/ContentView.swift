import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct ContentView: View {
    @EnvironmentObject private var controller: IOSVoiceController
    @State private var trialRecording = false
    @State private var showLLMImporter = false
    @State private var alertMessage: String?

    private var modelManager: IOSModelManager { controller.modelManager }

    var body: some View {
        NavigationStack {
            List {
                sessionSection
                trialSection
                modelsSection
                keyboardSection
                hotwordsSection
                historySection
            }
            .navigationTitle("Voice Input")
            .listStyle(.insetGrouped)
        }
        .fileImporter(
            isPresented: $showLLMImporter,
            allowedContentTypes: [UTType(filenameExtension: "gguf") ?? .data],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                guard let url = urls.first else { return }
                do {
                    try modelManager.importLLM(from: url)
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
    }

    // MARK: - Sections

    private var sessionSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    statusDot
                    Text(controller.statusText)
                        .font(.headline)
                    Spacer()
                    Text(controller.state.rawValue)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if let error = controller.errorMessage {
                    Text(error)
                        .font(.footnote)
                        .foregroundStyle(.red)
                }
                Text(sessionHint)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Button(controller.sessionActive ? "停止语音会话" : "开启后台语音会话") {
                    controller.toggleSession()
                }
                .buttonStyle(.borderedProminent)
            }
            .padding(.vertical, 4)
        } header: {
            Text("语音会话")
        }
    }

    private var trialSection: some View {
        Section {
            HStack {
                Button(trialRecording ? "结束试麦" : "开始试麦") {
                    trialRecording.toggle()
                    if trialRecording {
                        controller.startTrialDictation()
                    } else {
                        controller.stopTrialDictation()
                    }
                }
                .buttonStyle(.bordered)
                Spacer()
                LevelMeter(level: controller.audioLevel)
            }
            LabeledContent("识别原文") {
                Text(controller.trialRawText.isEmpty ? "—" : controller.trialRawText)
                    .multilineTextAlignment(.trailing)
            }
            LabeledContent("润色结果") {
                Text(controller.trialFinalText.isEmpty ? "—" : controller.trialFinalText)
                    .multilineTextAlignment(.trailing)
            }
            if !controller.trialFinalText.isEmpty {
                Button("复制润色结果") {
                    controller.copyToPasteboard(controller.trialFinalText)
                }
            }
        } header: {
            Text("现场试麦")
        } footer: {
            Text("可在主 App 内验证识别与润色效果；开启后台会话后，切回微信等 App 使用超矮语音键盘即可。")
        }
    }

    private var modelsSection: some View {
        ModelsSectionView(
            modelManager: controller.modelManager,
            showLLMImporter: $showLLMImporter,
            alertMessage: $alertMessage
        )
    }

    private var keyboardSection: some View {
        Section {
            Text("1. 打开「设置 → 通用 → 键盘 → 键盘」添加 Voice Input。\n2. 轻点该键盘并开启「允许完全访问」，以便扩展与主 App 通过 App Group 通信并拉起离线识别。")
                .font(.footnote)
            Button("打开系统设置") {
                guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
                UIApplication.shared.open(url)
            }
        } header: {
            Text("启用键盘")
        }
    }

    private var hotwordsSection: some View {
        Section {
            Toggle("自动润色", isOn: $controller.polishEnabled)
            TextEditor(text: $controller.hotwordsText)
                .frame(minHeight: 120)
                .font(.system(.body, design: .monospaced))
        } header: {
            Text("热词纠错")
        } footer: {
            Text("每行一条：`错词 => 正确词`。润色使用本地 Qwen3（需已导入模型）。")
        }
    }

    private var historySection: some View {
        Section {
            if controller.history.isEmpty {
                Text("暂无记录")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(controller.history) { item in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(item.finalText)
                        Text(item.rawASR)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        HStack {
                            Text(item.usedLLM ? "已润色" : "仅识别")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button("复制") {
                                controller.copyToPasteboard(item.finalText)
                            }
                            .font(.caption)
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
            if !controller.history.isEmpty {
                Button("清空历史", role: .destructive) {
                    controller.clearHistory()
                }
            }
        } header: {
            Text("最近识别")
        }
    }

    // MARK: - Helpers

    private var sessionHint: String {
        controller.sessionActive
            ? "后台音频会话已开启；180 秒无语音/无指令将自动结束。"
            : "开启后可在任意 App 使用离线语音键盘（需先下载模型）。"
    }

    private var statusDot: some View {
        Circle()
            .fill(controller.sessionActive ? Color.green : Color.gray.opacity(0.4))
            .frame(width: 10, height: 10)
    }
}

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
            Button("从魔搭极速下载 SenseVoice（241 MB）") {
                Task {
                    do { try await modelManager.downloadASRModel() }
                    catch { alertMessage = error.localizedDescription }
                }
            }
            .disabled(modelManager.isDownloading || modelManager.asrStatus.isReady)

            Divider()

            modelRow(kind: .polishLLM, status: modelManager.llmStatus)
            Button("从魔搭极速下载 Qwen3 润色模型（378 MB）") {
                Task {
                    do { try await modelManager.downloadLLMModel() }
                    catch { alertMessage = error.localizedDescription }
                }
            }
            .disabled(modelManager.isDownloading || modelManager.llmStatus.isReady)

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
            Text("离线模型")
        } footer: {
            Text("模型保存在 App Group 共享目录，主 App 与键盘扩展共用。")
        }
    }

    @ViewBuilder
    private func modelRow(kind: IOSModelKind, status: IOSModelStatus) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text(kind.displayName)
                    .font(.headline)
                Text(status.statusMessage)
                    .font(.caption)
                    .foregroundStyle(status.isReady ? .green : .secondary)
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

private struct LevelMeter: View {
    let level: Float

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.secondary.opacity(0.15))
                Capsule()
                    .fill(Color.accentColor)
                    .frame(width: geo.size.width * CGFloat(min(1, max(0, level * 12))))
            }
        }
        .frame(width: 72, height: 8)
    }
}
