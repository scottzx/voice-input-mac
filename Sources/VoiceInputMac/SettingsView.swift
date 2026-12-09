import SwiftUI
import VoiceInputCore

struct SettingsView: View {
    @EnvironmentObject private var state: AppState
    @State private var newHotwordWrong = ""
    @State private var newHotwordCorrect = ""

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
                LabeledContent("人声检测", value: state.vadBackendName)
                    .font(.caption)
                Slider(value: Binding(
                    get: { state.sensitivity },
                    set: { state.setSensitivity($0) }
                ), in: 0...1) {
                    Text("收音灵敏度")
                } minimumValueLabel: {
                    Text("防误触")
                } maximumValueLabel: {
                    Text("气口轻声")
                }
                HStack(spacing: 8) {
                    Button("嘈杂防误触") { state.setSensitivity(0.35) }
                    Button("标准") { state.setSensitivity(0.60) }
                    Button("气口轻声（推荐）") { state.setSensitivity(0.82) }
                }
                .controlSize(.small)
                Text("已内置 Silero 神经人声检测 + 气声自动增益：贴麦轻声/气口说话即可触发，同时自动过滤风扇与键盘敲击声。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            ScreenshotSettingsSection(model: state.screenshots)
            Section("整理") {
                Toggle("启用大模型整理", isOn: polisherBinding.enabled)
                Toggle("听写后自动口语整理（≥\(TextPolisher.autoPolishMinChars)字）", isOn: polisherBinding.autoPolishDictation)
                    .disabled(!state.polisherConfig.enabled)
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
                    LabeledContent("推理引擎", value: "内置 llama.xcframework（Metal）")
                        .font(.caption)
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
                    HStack {
                        Button("选择本地 GGUF…") {
                            state.chooseLocalPolishModel()
                        }
                        Button("重新扫描") {
                            state.refreshLocalLLMResources()
                        }
                    }
                    if state.isDownloadingPolishModel {
                        VStack(alignment: .leading, spacing: 6) {
                            ProgressView(value: state.polishDownloadProgress)
                            Text(state.polishDownloadStatus)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 4)
                    } else if !state.localPolishModels.contains(where: { $0.lastPathComponent == ModelDownloader.defaultPolishFileName }) {
                        Button("从魔搭极速下载 Qwen3 润色模型（378 MB）") {
                            state.downloadRecommendedPolishModel()
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    if state.localPolishModels.isEmpty {
                        Text("未在常用目录发现润色 GGUF。可直接一键从魔搭下载，或选择 ~/.transcribe_models 中的非 ASR 模型。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Picker("提示词模板", selection: polisherBinding.localPromptStyle) {
                        ForEach(PolisherLocalPromptStyle.allCases) { style in
                            Text(style.displayName).tag(style)
                        }
                    }
                    .pickerStyle(.menu)
                    Picker("单批上限", selection: polisherBinding.localMaxBatchChars) {
                        Text("80 字（更稳更快）").tag(80)
                        Text("120 字（推荐）").tag(120)
                        Text("180 字").tag(180)
                        Text("不分批").tag(0)
                    }
                    .pickerStyle(.menu)
                    LabeledContent(
                        "模型状态",
                        value: state.isPreparingLocalLLM ? "加载中…" : state.localLLMStatus.description
                    )
                    .font(.caption)
                    HStack {
                        Button("预加载模型") {
                            state.startLocalLLM()
                        }
                        .disabled(state.isPreparingLocalLLM || state.localLLMStatus.isLoaded)
                        Button("释放模型") {
                            state.stopLocalLLM()
                        }
                        .disabled(!state.localLLMStatus.isLoaded && !state.isPreparingLocalLLM)
                    }
                    Text("进程内直接调用内置 Metal 引擎，无需外部 llama-server。自动识别检测到 Qwen3-style 模型时关闭思考模式（temp=0.0）并启用 [口语整理] 模板、前缀 KV 缓存与 3 条安全护栏。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Toggle("本地采集手动纠偏数据", isOn: polisherBinding.collectCorrections)
                Toggle("全量记录转写与润色轨迹（供强模型离线打标）", isOn: polisherBinding.recordPolishTraces)
                if state.polisherConfig.recordPolishTraces || state.traceCount > 0 {
                    HStack {
                        Text("已记录 \(state.traceCount) 条")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("查看文件") {
                            state.revealTracesFile()
                        }
                        Button("清空记录") {
                            state.clearTraces()
                        }
                        .disabled(state.traceCount == 0)
                    }
                    Text("纯本地写入 polish_traces.jsonl，自动跳过密码框；可用 scripts/llm_polish_eval/label_traces.py 离线打标并导出微调集。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if state.polisherConfig.collectCorrections || state.correctionCount > 0 {
                    HStack {
                        Text("已采集 \(state.correctionCount) 条")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("查看文件") {
                            state.revealCorrectionsFile()
                        }
                        Button("导出训练对") {
                            state.exportCorrectionsForTraining()
                        }
                        .disabled(state.correctionCount == 0)
                    }
                    if !state.suggestedHotwords.isEmpty {
                        Button("一键加入 \(state.suggestedHotwords.count) 条高频纠偏热词") {
                            state.applySuggestedHotwords()
                        }
                    }
                    Text("仅在非密码框内短暂观察上屏后 10 秒的小幅修改（≤35%），纯本地落盘，便于后续增量微调。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            hotwordsSection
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

    private var hotwordsSection: some View {
        let builtInCount = HotwordDictionary.builtInRules(for: state.polisherConfig.enabledBuiltInHotwordCategories).count
        let customCount = HotwordDictionary.parse(state.polisherConfig.hotwordsText).count
        let effectiveCount = state.polisherConfig.effectiveHotwordRules.count

        return Section("识别后热词替换") {
            Text("识别出字后按最长词优先确定性替换（不开大模型润色也生效）。当前共生效 \(effectiveCount) 条：内置 \(builtInCount) 条 + 自定义 \(customCount) 条。")
                .font(.caption)
                .foregroundStyle(.secondary)

            ForEach(HotwordPresetCategory.allCases) { category in
                Toggle(isOn: Binding(
                    get: { state.polisherConfig.enabledBuiltInHotwordCategories.contains(category) },
                    set: { state.toggleBuiltInHotwordCategory(category, enabled: $0) }
                )) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(category.displayName)（\(category.rules.count) 条）")
                        Text(category.subtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            HStack(spacing: 6) {
                TextField("听错的词（如 麦克端）", text: $newHotwordWrong)
                    .textFieldStyle(.roundedBorder)
                Text("→")
                    .foregroundStyle(.secondary)
                TextField("正确词（如 Mac端）", text: $newHotwordCorrect)
                    .textFieldStyle(.roundedBorder)
                Button("添加") {
                    state.addCustomHotword(wrong: newHotwordWrong, correct: newHotwordCorrect)
                    newHotwordWrong = ""
                    newHotwordCorrect = ""
                }
                .disabled(
                    newHotwordWrong.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        || newHotwordCorrect.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                )
            }

            DisclosureGroup("编辑个人自定义词库（\(customCount) 条）") {
                TextEditor(text: polisherBinding.hotwordsText)
                    .font(.system(.body, design: .monospaced))
                    .frame(minHeight: 84)
                Text("每行一条，支持 错词 -> 正确词 或 错词 => 正确词；个人规则优先级高于内置词库。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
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
            Text("按下 ⌃A 后拖拽框选，实时显示像素尺寸；松手后可拖动或缩放选区。功能键：⏎ / ⌘C / C 复制截图，O / ⌘O 识别文字并复制（Apple 原生 OCR），S / ⌘S 直接保存到 \(ScreenshotNaming.displayPath(ScreenshotDestination.directory()))（文件名 Screenshot-YYYYMMDD-HHmmss.png），⇧⌘S 或「另存为…」自选位置，Esc 取消。多显示器与 Retina 原生分辨率裁剪均已支持。")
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
