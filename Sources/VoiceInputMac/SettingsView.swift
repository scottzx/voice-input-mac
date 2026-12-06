import SwiftUI
import VoiceInputCore

struct SettingsView: View {
    @EnvironmentObject private var state: AppState

    var body: some View {
        Form {
            Section("麦克风") {
                Picker("输入设备", selection: Binding(
                    get: { state.selectedInputUID },
                    set: { state.setInputDevice(uid: $0) }
                )) {
                    Text("系统默认").tag("")
                    ForEach(state.inputDevices) { device in
                        Text(device.menuLabel).tag(device.uid)
                    }
                }
                .pickerStyle(.radioGroup)
                .labelsHidden()
                Text(state.currentInputLabel)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                LabeledContent("权限", value: state.micGranted ? "已授权" : "未授权")
            }
            Section("听写") {
                Picker("听写热键", selection: Binding(
                    get: { state.recordingKeyChoice },
                    set: { state.setRecordingKeyChoice($0) }
                )) {
                    ForEach(AppState.RecordingKeyChoice.allCases) { choice in
                        Text(choice.display).tag(choice)
                    }
                }
                .pickerStyle(.radioGroup)
                Text("单击听写热键切换开关，长按按住说话。单击或双击右 ⌥ 整理选中文字。已内置组合键拦截：按住 Command 时按 C、V 等组合键绝对不会误触发录音。")
                    .foregroundStyle(.secondary)
                Slider(value: Binding(
                    get: { state.sensitivity },
                    set: { state.setSensitivity($0) }
                ), in: 0...1) {
                    Text("VAD 灵敏度")
                } minimumValueLabel: {
                    Text("迟钝")
                } maximumValueLabel: {
                    Text("灵敏")
                }
            }
            ScreenshotSettingsSection(model: state.screenshots)
            Section("整理") {
                Toggle("启用大模型整理", isOn: polisherBinding.enabled)
                Picker("整理模式", selection: polisherBinding.mode) {
                    Text("远端 / OpenAI 兼容").tag(PolisherMode.remote)
                    Text("本地离线 GGUF").tag(PolisherMode.local)
                }
                .pickerStyle(.segmented)

                if state.polisherConfig.mode == .remote {
                    TextField("Base URL", text: polisherBinding.baseURL)
                        .textFieldStyle(.roundedBorder)
                    SecureField("API Key（本地服务可留空）", text: polisherBinding.apiKey)
                        .textFieldStyle(.roundedBorder)
                    HStack {
                        TextField("模型名", text: polisherBinding.model)
                            .textFieldStyle(.roundedBorder)
                        Button(state.isFetchingModels ? "获取中…" : "刷新模型") {
                            state.fetchAvailableModels()
                        }
                        .disabled(state.isFetchingModels || state.polisherConfig.baseURL.isEmpty)
                    }
                    if !state.availableModels.isEmpty {
                        Picker("选择模型", selection: polisherBinding.model) {
                            Text("（手动输入）").tag("")
                            ForEach(state.availableModels, id: \.self) { id in
                                Text(id).tag(id)
                            }
                        }
                        .pickerStyle(.menu)
                    }
                    DisclosureGroup("系统提示词") {
                        TextEditor(text: polisherBinding.systemPrompt)
                            .font(.system(.body, design: .monospaced))
                            .frame(minHeight: 90)
                    }
                    Text("兼容 OpenAI Chat Completions 接口的任意服务都能用，例如 OpenAI / DeepSeek / Moonshot / 自建网关 / 本地 Ollama 或 llama-server。本地兼容端点无需填写 API Key。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    LabeledContent(
                        "llama-server",
                        value: state.detectedLlamaServerPath ?? "未检测到"
                    )
                    .font(.caption)
                    HStack {
                        Button("选择 llama-server…") {
                            state.chooseLlamaServer()
                        }
                        Button("重新扫描") {
                            state.refreshLocalLLMResources()
                        }
                    }
                    Picker("润色模型", selection: polisherBinding.localModelPath) {
                        Text("（选择本地 GGUF）").tag("")
                        ForEach(state.localPolishModels, id: \.path) { url in
                            Text(url.lastPathComponent).tag(url.path)
                        }
                        if !state.polisherConfig.localModelPath.isEmpty,
                           !state.localPolishModels.contains(where: { $0.path == state.polisherConfig.localModelPath }) {
                            Text(URL(fileURLWithPath: state.polisherConfig.localModelPath).lastPathComponent + "（自定义）")
                                .tag(state.polisherConfig.localModelPath)
                        }
                    }
                    .pickerStyle(.menu)
                    Button("选择本地 GGUF…") {
                        state.chooseLocalPolishModel()
                    }
                    if state.localPolishModels.isEmpty {
                        Text("未在常用目录发现润色 GGUF。可选择 ~/.transcribe_models 中的非 ASR 模型。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    TextField("本地端口", value: polisherBinding.localPort, format: .number)
                        .textFieldStyle(.roundedBorder)
                    LabeledContent(
                        "服务状态",
                        value: state.isPreparingLocalLLM ? "启动中…" : state.localLLMStatus.description
                    )
                    .font(.caption)
                    HStack {
                        Button("启动本地服务") {
                            state.startLocalLLM()
                        }
                        .disabled(state.isPreparingLocalLLM || state.localLLMStatus.isRunning)
                        Button("停止本地服务") {
                            state.stopLocalLLM()
                        }
                        .disabled(!state.localLLMStatus.isRunning && !state.isPreparingLocalLLM)
                    }
                    Text("本地模式完全离线，整理时自动按需启动 llama-server。服务使用 <text> 标签与 few-shot 防止小模型回答、执行口述指令或受提示词注入影响。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Section("模型") {
                if let path = state.modelPath {
                    let desc: String = {
                        if state.usingBundledModel { return "内置 \(ModelLocator.defaultFileName)" }
                        if state.isSharedModel { return "共享模型 \(ModelLocator.defaultFileName)" }
                        return URL(fileURLWithPath: path).lastPathComponent
                    }()
                    Text(desc)
                    Text(path)
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                        .foregroundStyle(.secondary)
                    if !state.backendName.isEmpty {
                        Text("后端 \(state.backendName)")
                    }
                } else {
                    Text("未找到识别模型")
                        .foregroundStyle(.red)
                    if state.isDownloadingModel {
                        VStack(alignment: .leading, spacing: 6) {
                            ProgressView(value: state.downloadProgress)
                            Text(state.downloadStatus)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 4)
                    } else {
                        Button("从 ModelScope 极速下载推荐模型 (SenseVoice)") {
                            state.downloadRecommendedModel()
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
                HStack {
                    Button("选择本地其他模型…") {
                        state.chooseModel()
                    }
                    if state.modelPath != nil {
                        Button("使用默认推荐路径") {
                            state.useDefaultModel()
                        }
                        .disabled(state.usingBundledModel || state.isSharedModel)
                    }
                }
            }
            Section("权限") {
                LabeledContent("辅助功能", value: state.accessibilityTrusted ? "已授权" : "未授权")
                Button("授予辅助功能…") {
                    state.promptAccessibility()
                }
            }
            Section {
                LabeledContent(
                    "版本号",
                    value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "开发版本"
                )
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
            }
        }
        .formStyle(.grouped)
        .frame(width: 480, height: 650)
        .onAppear {
            state.refreshPermissions()
            state.refreshInputDevices()
            state.refreshLocalLLMResources()
        }
    }

    private var polisherBinding: Binding<PolisherConfig> {
        Binding(
            get: { state.polisherConfig },
            set: { state.updatePolisherConfig($0) }
        )
    }
}

/// Screenshot settings live in their own view so `ScreenshotCoordinator`'s own
/// `@Published` values are observed, and so the block merges without touching the
/// dictation/polish sections.
private struct ScreenshotSettingsSection: View {
    @ObservedObject var model: ScreenshotCoordinator

    var body: some View {
        Section("截图") {
            Toggle("启用 ⌃A 快速截图", isOn: Binding(
                get: { model.enabled },
                set: { model.setEnabled($0) }
            ))
            Button("快速截图 (⌃A)") {
                model.start()
            }
            LabeledContent("屏幕录制", value: model.screenRecordingGranted ? "已授权" : "未授权")
            HStack {
                Button("授予屏幕录制权限…") {
                    model.requestScreenRecording(openSettings: true)
                }
                Button("打开系统设置") {
                    ScreenCaptureAccess.openSettings()
                }
                .opacity(model.screenRecordingGranted ? 0.5 : 1)
            }
            Text("按下 ⌃A 后拖拽框选，实时显示像素尺寸；松手后可拖动或缩放选区。功能键：⏎ / ⌘C / C 复制到剪贴板，S / ⌘S 直接保存到 \(ScreenshotNaming.displayPath(ScreenshotDestination.directory()))（文件名 Screenshot-YYYYMMDD-HHmmss.png），⇧⌘S 或「另存为…」自选位置，Esc 取消。多显示器与 Retina 原生分辨率裁剪均已支持。")
                .font(.caption)
                .foregroundStyle(.secondary)
            if model.enabled && !model.hotkeyRegistered {
                Text("⌃A 注册失败：可能被其它 App 占用。可先点上面的「快速截图」，或在菜单里触发。")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        }
        .onAppear {
            model.refreshPermission()
        }
    }
}
