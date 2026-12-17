# PRD：VAD 与语义端点检测（Smart Turn）优化接入方案

| | |
|---|---|
| 文档状态 | 待评审（方案与排期初稿，开发动作待拍板） |
| 版本 | v0.1 |
| 日期 | 2026-12-16 |
| 负责人 | Scott |
| 关联文档 | [ASR 领域适配 PRD](asr-domain-adaptation-prd.md)、[ASR 引擎选型调研](asr-engine-evaluation-2026-12.md)、[Jev-Tiny M3 实测基准报告](file:///Users/scott/Documents/01-开发项目/模型训练/语音模型/Qwen-Audio-3.1-Jev-Tiny-ONNX-INT8/benchmark_m3_report.md) |

---

## 0. 一句话

**不替换**已内置的 CoreML `SileroVAD v6`（0.22 ms/帧、~5 MB、MIT），而是在其之上抽象可插拔的**两段式语义端点检测（Smart Turn）**：默认零开销保持不变，macOS 可选外挂 `Qwen-Audio-3.1-Jev-Tiny-ONNX-INT8`（前缀缓存整段判尾 ~134 ms）解决「说完仍死等 560 ms」与「中途思考停顿被误切」的双难问题，同时严格隔离 **CC BY-NC-SA 4.0** 权重许可边界，Mac 独立听写与 DSH 插件双端共用一条管线受益。

---

## 1. 现状基线与痛点

### 1.1 代码库现状（重要纠偏）

当前 `VoiceInputMac` **已经不是纯能量 VAD**，默认主链路已是神经 VAD：

- 入口：[AudioPipeline.swift](file:///Users/scott/Documents/01-开发项目/1agents/apps/voice_input_mac/Sources/VoiceInputShared/AudioPipeline.swift) 默认优先加载随包内置的 `SileroVAD.mlmodelc`（Silero VAD v6.0.0，MIT 协议，CoreML `.cpuOnly`），仅加载失败时降级到 [EnergyVAD.swift](file:///Users/scott/Documents/01-开发项目/1agents/apps/voice_input_mac/Sources/VoiceInputShared/EnergyVAD.swift)。
- 编排：[DictationSessionEngine.swift](file:///Users/scott/Documents/01-开发项目/1agents/apps/voice_input_mac/Sources/VoiceInputShared/DictationSessionEngine.swift) 消费 `AudioPipeline.Snapshot`，在 `inSpeech == true` 期间每 `0.45 s` 用 SenseVoice + `StableStreamingPrefix`（LocalAgreement-2）吐出 `.partial`；收到 `.speechEnd(pcm)` 后进入 SenseVoice 整段转写 → `.draft` →（可选 LLM 润色）→ `.final`。
- DSH 插件：[LocalBridgeServer.swift](file:///Users/scott/Documents/01-开发项目/1agents/apps/voice_input_mac/Sources/VoiceInputCore/LocalBridgeServer.swift) 与 [dsh-plugin/src/client.jsx](file:///Users/scott/Documents/01-开发项目/1agents/apps/voice_input_mac/dsh-plugin/src/client.jsx) / [draft-sync.js](file:///Users/scott/Documents/01-开发项目/1agents/apps/voice_input_mac/dsh-plugin/src/draft-sync.js) 无论是浏览器 WebMic（`audioSource: "client"` 推 PCM）还是 Mac 麦克风（`audioSource: "mac"`），**都走同一个 `AudioPipeline`**。

### 1.2 现有 VAD 与 Jev-Tiny 实测横评（Apple M3, 16 GB）

| 能力维度 | `SileroVAD v6`（现默认） | `Jev-Tiny` 流式模式（160 ms/步） | `Jev-Tiny` 整段前缀缓存（Smart Turn） |
|---|---|---|---|
| **单步/单次耗时** | **~0.22 ms / 32 ms 帧** | 46.05 ms / 160 ms 块（P95 58.9 ms） | **P50 133.6 ms / P95 171.0 ms**（原版 494.6 ms） |
| **常驻内存 RSS** | **~5 MB** | 1,016–1,656 MB（峰值 1,689 MB） | 1,016–1,328 MB（峰值 **1,594 MB**） |
| **磁盘占用** | < 2 MB（内置 `.mlmodelc`） | 917 MB（3 图 ONNX + tokenizer） | 同左（共用模型） |
| **算力占用** | CPU（不占 Metal） | CPU 4 线程（不占 Metal） | CPU 4 线程（不占 Metal） |
| **气口轻声 / 抗键噪** | 已支持（-54 dBFS，过滤风扇/键盘） | 语音 vs 噪音 10/10（合成集） | 同左 |
| **语义判尾（Smart Turn）** | ❌ 无（纯机械静音计时） | ❌ 仅 50%（末尾静音概率回落） | ✅ **9/10（90%）**：完整句 `0.995` vs 未完停顿 `0.002–0.031` |
| **长会话上限** | 无限 | `MAX_TOKENS = 2048`（约 2.5 分钟需重置） | 单次截取最近 2–4 秒，无累计漂移 |
| **开源许可** | **MIT**（可随 App / 插件分发） | **CC BY-NC-SA 4.0**（禁止商用 + 传染） | **CC BY-NC-SA 4.0** |
| **iOS 可用性** | ✅ 后台音频安全 | ❌ 内存与 App Store 合规均不可行 | ❌ 仅限 macOS 可选 |

### 1.3 真正要解决的产品痛点

`SileroVAD v6` 的帧级检测已经又快又省，**真正的瓶颈在"机械固定静音时长"（`hangoverMs = 560 ms`）导致的二选一矛盾**：

1. **短句/指令收尾拖沓**：说完「帮我查一下明天下午三点的日程」，Silero 仍必须硬等 `560 ms` 静音才发 `.speechEnd`；若用户调成「长句档」（`720 ms`），每次收尾更显迟钝。
2. **思考停顿误切句**：口述复杂提示词或中英混排技术方案时（如「你帮我给项目经理发一条消息，内容是……[停顿 650 ms]……明天上午十点评审」），560 ms 到点立刻被劈成两段独立 `utterance`，导致：
   - SenseVoice 失去上下文，断句标点错乱；
   - `TextPolisher` 把半句话当整句润色，产生两次割裂的 `.draft` → `.final` 回改跳动。

### 1.4 上游基准数据需诚实标注的 2 个局限

1. **评测集为合成 TTS**：当前 10 条 Smart Turn 样本全由 macOS `say -v Tingting` 合成（其中 `incomplete_02`「我本来想说如果明天有空的话」因 TTS 降调被误判 `0.7349`），**尚未在真人自然口语/气息停顿/中英混排上验证**。
2. **内存贴线**：单进程空闲 RSS `1,016 MB`，连续 3 次推理后 `1,327.8 MB`（略超 1,300 MB 预设线），前缀缓存压测峰值 `1,594 MB`——必须设计懒加载、空闲卸载与内存共存护栏，不能无脑常驻。

---

## 2. 决策基调（建议确立的 7 条原则）

| # | 决策 | 说明 |
|---|---|---|
| **D1** | **默认体验零退化、零增重** | 默认仍为 `SileroVAD v6 (CoreML) + 固定规则端点`；Smart Turn 作为 **macOS 可选高级端点器（默认关闭）**；iOS 端本期不接入。 |
| **D2** | **严格遵守许可隔离红线** | `VoiceInputMac` 仓库/DMG/iOS IPA 与 `@1agents/dsh-plugin-voice-input-mac`（MIT）**绝不打包、不分发、不镜像** Jev-Tiny 权重及 CC BY-NC-SA 衍生代码；仅提供可插拔接口与本地路径/端点配置，UI 与 README 明确提示「仅限个人非商用」。 |
| **D3** | **两段式职责拆分，不替代 Stage-1** | Stage-1 帧级 VAD 坚持用 `SileroVAD v6`（0.22 ms）；Jev-Tiny **只作为 Stage-2 整段前缀缓存 Smart Turn 判尾器**，不用其 160 ms 流式模式跑判尾，也不默认取代 Silero 做常驻 VAD。 |
| **D4** | **完全非阻塞 + 故障开放（Fail-Open）** | Smart Turn 推理（~134 ms）绝不阻塞 `AudioPipeline.queue`；超 250 ms 超时、服务异常或模型未就绪时自动静默回退到 Silero 560 ms hangover；判尾在途用户一旦开口续说，立即丢弃过期判定。 |
| **D5** | **接口先于模型（Provider 抽象）** | 在 `VoiceInputShared` 抽象 `TurnDetectorProvider` 协议，先接 Jev-Tiny 验证收益；未来如切换 Apache/BSD 协议的小模型（如 Pipecat Smart Turn ONNX/CoreML），上层管线零改动。 |
| **D6** | **内存可控：懒加载 + 空闲卸载** | 参考 `LlamaEngine` 模式：仅听写启动时按需激活，空闲 N 分钟自动释放约 1.3–1.6 GB 内存；16 GB 机型同时开启高内存模型时给出降级/提醒。 |
| **D7** | **先过真人评测与评审，再写生产代码** | 先完成 M0 真人停顿评测集校准与方案评审，再进入 M1–M2 工程实现。 |

---

## 3. 架构设计与现有链路衔接

### 3.1 总体数据流（Mac 独立听写 + DSH 插件双端统一）

```mermaid
flowchart LR
    A1["Mac 麦克风<br/>AudioCapture"] --> P["AudioPipeline<br/>(serial audioQueue)"]
    A2["DSH 网页麦克风<br/>POST /v1/dictation/audio"] --> P

    subgraph S1["Stage-1: 毫秒级帧级 VAD (默认内置, MIT)"]
        P --> V["SileroVAD v6<br/>(CoreML CPU, 0.22ms/32ms)"]
    end

    V -- "speechStart / 实时流" --> E["DictationSessionEngine"]
    V -- "静音达 288ms<br/>且已说 >= 600ms<br/>(非阻塞发射 pauseDetected)" --> Q["turnQueue (异步串行)"]

    subgraph S2["Stage-2: 可选 Smart Turn (默认关闭)"]
        Q --> TD["TurnDetectorProvider<br/>(Phase1 Sidecar / Phase2 ORT)"]
    end

    TD -- "prob >= 0.72<br/>且 generation 未失效" --> C1["立即 commit<br/>emit speechEnd (~422ms)"]
    TD -- "prob <= 0.30<br/>且 generation 未失效" --> C2["延长 hangover 至 1500ms<br/>保持 capturing + partial"]
    TD -- "中间区 / 超时>250ms / 失败" --> C3["Fail-Open<br/>维持 Silero 默认 560ms"]

    C1 --> E
    C2 -. "若用户续说: generation++ 丢弃在途结果" .-> V
    C3 --> E

    E -- "partial / draft / final" --> OUT1["InlineUtteranceEditor<br/>(Mac 全局上屏)"]
    E -- "utterance / phase 事件" --> OUT2["LocalBridgeServer<br/>-> dsh-plugin draft-sync.js"]
```

### 3.2 两段式端点状态机（核心时序与防竞态）

当前 [SileroVAD.swift](file:///Users/scott/Documents/01-开发项目/1agents/apps/voice_input_mac/Sources/VoiceInputShared/SileroVAD.swift#L273-L289) 的断句逻辑是单阈值 `silenceRun >= activeHangoverFrames`。升级为两段式后，状态机只新增 3 个最小概念，**不改变无 TurnDetector 时的任何帧级行为**：

1. **触发探测（Probe Trigger）**：
   - 条件：`inSpeech == true`、启用了 `TurnDetectorProvider`、当前句累计语音 ≥ `minProbeSpeechMs`（默认 `600 ms`）、连续静音达到 `probeSilenceMs`（默认 `288 ms` = 9 × 32 ms 帧），且本次静音段尚未触发过探测。
   - 动作：从当前 `utterance` 缓冲区无损截取尾部 `windowMs`（默认 `3_500 ms`，范围 2–4 秒，包含当前约 288 ms 尾部静音），递增 `pauseGeneration`（与 `utteranceGeneration` 绑定），发出非阻塞信号交给 `AudioPipeline` 的异步 `turnQueue`。
   - **此时不结束句子**：Silero 的生效 hangover 暂保持在 `fallbackHangoverMs`（默认 `560 ms`），保证就算 Stage-2 卡死也不会拖慢原有体验。

2. **判尾在途的竞态取消（Barge-in / Resume Guard）**：
   - 在 Stage-2 推理的 ~134 ms 内，若 Silero 任一 32 ms 帧重新检测到人声（`prob >= startThreshold` 连续 1–2 帧或 `silenceRun` 清零），立刻递增 `pauseGeneration`。
   - Stage-2 返回后先回 `AudioPipeline.queue` 校验 `(utteranceGeneration, pauseGeneration)` 是否仍匹配当前静音段；不匹配则**直接丢弃结果**，零副作用。

3. **三区决策落点**：
   - **高置信完句（`prob >= commitThreshold`，拟 `0.72`）**：立即调用 `commitActiveUtterance()` 切出 `.speechEnd(pcm)`（保留 180 ms 尾音防吞辅音）。端到端静音等待 = `288 ms + 134 ms ≈ 422 ms`（相比默认 560 ms 提前 ~140 ms；相比长句档 720 ms 提前 ~300 ms）。
   - **低置信未完句（`prob <= holdThreshold`，拟 `0.30`）**：将本句当前静音段的有效 `hangoverMs` 动态放宽至 `holdHangoverMs`（拟 `1_500 ms`，受 `maxUtteranceMs = 18_000` 和 `softSplitMs = 10_000` 约束），同时 `AppState` / `Bridge` 可将状态提示切为 `"停顿续听中…"`（阶段仍保持 `.capturing`，`.partial` 持续有效）。可选：静音达 `900 ms` 时做一次二检，防止用户真不说了还要白等 1.5 秒。
   - **灰区（`0.30 < prob < 0.72`）或超时（`> 250 ms`）或错误**：维持默认 `560 ms` 静音切段，并在日志中记录 `turnFallbackReason` 便于调参。

### 3.3 为什么不需要运行时 `tokenizers`（消除上游依赖坑）

检查上游 `space_runtime/jev_onnx/pipeline.py` 与 `questions.py` 可确认：

- 整段推理 `predict()` 实际只用到两个静态整型数组：`single_prefix_ids` 和 `single_suffix_ids`。
- 只要问题固定为 Smart Turn（`"Has the speaker finished their current conversational turn by the end of this audio?"`），即可在离线导出/模型初始化时生成 1 个几 KB 的 `smart_turn_pack.json`（只存整数 token IDs），**运行时完全不加载 `tokenizer.json`，彻底消除 `tokenizers==0.22.2` 版本锁坑**，同时让未来 Phase 2 的 Swift/C++ ORT 实现难度直降一个量级（省去在 Swift 中嵌入 Rust BPE tokenizer）。
- 启动时对 `single_prefix_ids` 预跑 1 次 decoder 缓存 4 元组状态 `(conv_states, recurrent_states, past_keys, past_values)`，每次推理仅跑 `frontend.onnx` + `audio.onnx` + `decoder(audio_embeds + suffix_ids, cached_prefix_state)`，即可稳定复现 **P50 133.6 ms / P95 171.0 ms**。

### 3.4 抽象接口草案（`VoiceInputShared`）

```swift
public struct TurnDecision: Sendable, Equatable {
    /// 句末完成概率 0.0...1.0
    public let endOfTurnProbability: Float
    public let latencyMs: Int
    public let providerName: String
}

public protocol TurnDetectorProvider: Sendable {
    var backendName: String { get }
    var isReady: Bool { get }
    /// 对最近 2–4 秒 16kHz mono Float32 PCM 做句末判定；返回 nil 表示降级回规则端点
    func evaluateEndOfTurn(pcm16k: [Float], timeoutMs: Int) async -> TurnDecision?
}

public struct SmartTurnConfig: Codable, Equatable, Sendable {
    public var enabled: Bool = false
    public var probeSilenceMs: Int = 288        // 9 * 32ms
    public var minProbeSpeechMs: Int = 600
    public var trailingWindowMs: Int = 3_500    // 送检尾部窗口
    public var commitThreshold: Float = 0.72
    public var holdThreshold: Float = 0.30
    public var holdHangoverMs: Int = 1_500
    public var secondProbeSilenceMs: Int = 900  // 续听二次判尾，0 表示关闭
    public var timeoutMs: Int = 250
}
```

### 3.5 与 `VoiceInputMac` 事件体系 & DSH 插件的衔接

| 组件 | 改动范围 | 兼容性 |
|---|---|---|
| `AudioPipeline` / `SileroVAD` | 新增可选 `turnDetector: TurnDetectorProvider?` 与非阻塞 `pauseDetected` 钩子、动态 `extendCurrentHangover` / `commitActiveUtterance` | 默认 `turnDetector == nil`，行为 100% 不变 |
| `DictationSessionEngine` | **基本零改动**：继续只处理 `.speechStart` / `.speechEnd` / `.discardedShort` 与 `.partial` / `.draft` / `.final`；思考续听期间 `.partial` 自然保持活跃，完句后一次性触发完整 `.draft` → `.final` | 100% 兼容现有 `InlineUtteranceEditor` 与队列顺序 |
| `LocalBridgeServer` | `/v1/health` 追加可选字段：`vadBackend`、`turnDetectorBackend`、`turnDetectorReady`；`phase` 事件复用既有 `statusLine` 字段透传 `"停顿续听中…"` | **向后兼容**，旧版 DSH 插件忽略新字段即可正常工作 |
| `dsh-plugin` (`@1agents/dsh-plugin-voice-input-mac`) | `draft-sync.js` 与 `contract.js` **零破坏改动**；`client.jsx` 状态胶囊自动展示后端 `statusLine`；README 增加可选 Smart Turn 外挂配置说明与 CC BY-NC-SA 4.0 提示 | 保持 MIT 协议，**绝不打包任何模型权重或 Python/ORT 依赖** |
| `SettingsView.swift` | 「听写」分区新增「语义断句（实验性 / Smart Turn）」折叠区：总开关、Provider 选择（关闭 / 本地服务 / 后续原生目录）、端点健康检测按钮、显式「第三方权重 CC BY-NC-SA 4.0 仅限个人非商用」提示 | 默认折叠关闭，不打扰普通用户 |

---

## 4. 运行时落地形态对比（两阶段策略）

| 维度 | 方案 A：本地 Loopback Sidecar（**推荐 Phase 1**） | 方案 B：进程内 Swift/C++ 链接 `libonnxruntime`（**可选 Phase 2**） |
|---|---|---|
| **交互方式** | `VoiceInputMac` 通过 `127.0.0.1` HTTP（raw float32 PCM body）调独立 `jev-turn-daemon`（IPC ~1 ms） | Swift 调 C/C++ wrapper 直接跑 3 个 ONNX Session |
| **开发工期** | **2–3 天**（直接复用已验证的前缀缓存逻辑） | 7–10 天（`onnxruntime` xcframework 集成、C++ 状态张量胶水、签名/公证适配） |
| **App 体积与构建影响** | **零影响**（不动 `Package.swift` / DMG / 公证） | `.app` 增重 ~20–35 MB，需维护 `onnxruntime` 预编译二进制 |
| **许可隔离度** | **最强**（Sidecar 与权重完全在 `.app` 和 DSH 插件包之外） | 合格（只要不打包权重，用户自选目录） |
| **进程崩溃与内存回收** | Sidecar 崩不影响听写；空闲超时退出可直接归还 **100% OS 物理内存** | 需小心 ORT Arena 内存碎片，卸载后常驻内存释放不如独立进程彻底 |
| **用户配置门槛** | 需本机安装独立 daemon（可提供一条 CLI 安装脚本） | 设置里选模型目录即可，零 Python 依赖 |

**结论**：先用 **方案 A（Sidecar）** 完成 M0–M3 真人验证与日常灰度；只有当 M3 真实听写数据证明「语义断句收益显著且长期值得维护」，再按需在 M4 决定是否投入方案 B 或直接切换更轻量的 BSD/Apache 模型。

---

## 5. 内存预算与 Apple M3 (16 GB) 共存策略

| 运行组合（Mac 进程合计） | 估算常驻 RSS | 峰值 RSS | 16 GB M3 评估 |
|---|---|---|---|
| 默认栈：SenseVoice (276 MB) + Silero (5 MB) | ~320 MB | ~400 MB | 极轻 |
| 默认栈 + **Jev-Tiny Smart Turn** | **~1.4–1.6 GB** | **~1.9 GB** | 舒适可控 |
| 默认栈 + 本地 Qwen3-0.6B 润色 (~450 MB) + **Jev-Tiny** | **~1.8–2.1 GB** | **~2.4 GB** | 可控，建议空闲卸载 |
| Qwen3-ASR-0.6B (1.34 GB) + 本地润色 (0.5–1.2 GB) + **Jev-Tiny** (1.3–1.6 GB) | **~3.2–4.2 GB** | **~4.8 GB** | ⚠️ 偏重，需内存护栏 |

**必备内存护栏**：
1. **空闲自动卸载（Idle Unload）**：Sidecar 连续空闲 `180 s`（可配）无判尾请求即自动释放 ONNX Session 或退出，下次听写开启时在后台热拉起（冷加载实测仅 `1.18 s`）。
2. **听写启动预热**：`AppState.startListening()` 发起异步 `/v1/warmup`（不阻塞麦克风采集启动），保证第一句停顿时前缀缓存已就绪。
3. **系统内存压力降级**：监听 macOS `DispatchSource.makeMemoryPressureSource`（`.warning` / `.critical`），压力触发时自动暂停调用 Smart Turn 并通知 Sidecar 释放内存，听写无缝退回 Silero 560 ms。

---

## 6. 接入排期（M0 ~ M4）

按依赖顺序分 5 个里程碑，每一步都有可验证的过线标准：

| 阶段 | 预计工期 | 核心交付物 | 验收检查（Gate） |
|---|---|---|---|
| **M0：真人评测与离线校准** | 1–2 天 | 1. 采集 ≥ 40 条真人中文/中英混排音频（完整句 15 + 思考停顿 15 + 复杂长句/多子句 5 + 真实键盘/咳嗽噪音 5）<br/>2. 生成无 `tokenizers` 依赖的 `smart_turn_pack.json`<br/>3. 跑通前缀缓存评测脚本，输出 ROC/阈值曲线与误判分析 | 真人集 Smart Turn 准确率 ≥ 88%；P50 ≤ 150 ms / P95 ≤ 200 ms；确定 `commitThreshold` / `holdThreshold` 初值 |
| **M1：Core 管线可插拔化** | 2–3 天 | 1. `VoiceInputShared` 新增 `TurnDetectorProvider`、`SmartTurnConfig`、`TurnDecision`<br/>2. `SileroVAD` 新增非阻塞 `pauseDetected` 与 `pauseGeneration` 竞态保护、`extendCurrentHangover` / `commitActiveUtterance`<br/>3. `AudioPipeline` 接入 `turnQueue` 异步调度与 250 ms 超时 Fail-Open<br/>4. 补齐单元测试（Mock `TurnDetectorProvider` 覆盖：早交、续听、续说竞态取消、超时回退、关闭态零回归） | `swift test` 全部通过；关闭 Smart Turn 时既有 `SileroVADTests` / `EnergyVADTests` 零改动全绿 |
| **M2：Sidecar + 设置 UI + DSH 联调** | 2–3 天 | 1. 独立脚本 `scripts/turn_daemon/`（前缀缓存 + 无 tokenizer + `127.0.0.1` HTTP + 空闲自卸载）<br/>2. `VoiceInputCore` 新增 `HTTPTurnDetectorProvider`（含启动预热与内存压力降级）<br/>3. `SettingsView` 增加实验性开关、连接测试、CC BY-NC-SA 4.0 非商用声明<br/>4. `LocalBridgeServer` `/v1/health` 透出端点器状态；DSH 插件联调 WebMic & MacMic 双路径 | 端到端实机联调通过；`npm pack --dry-run` 与 `make app` 产物零权重、零 NC 依赖 |
| **M3：一周真实听写灰度观测** | 5–7 天 | 1. 埋点只写本地 `os_log`（`endpointReason`: `smartCommit` / `smartHold` / `secondProbe` / `timeoutFallback` / `sileroDefault`、`savedMs`、`latencyMs`）<br/>2. 覆盖日常 Mac 听写 + DSH 对话框两种高频场景 | 输出 M3 实测报告：平均完句提前量、思考停顿防误切成功率、16 GB M3 共存峰值 RSS |
| **M4：长期演进决策点** | 0.5 天评审 | 根据 M3 数据三选一：<br/>- **路线 A**：保留 Sidecar + 一键启停工具<br/>- **路线 B**：升级进程内 Swift/C++ `libonnxruntime`（仍不打包权重）<br/>- **路线 C**：通过既有 `TurnDetectorProvider` 换接更轻量的 BSD/Apache 协议 Smart Turn 模型 | 形成正式架构决策记录 |

---

## 7. 验收标准

| # | 标准 | 量化判定 |
|---|---|---|
| **A1** | 默认体验零回归 | 关闭 Smart Turn 时，Mac/iOS 帧级 VAD 延迟、内存、单测与当前版本完全一致 |
| **A2** | 真人语义判尾质量 | M0 真人评测集（≥ 40 条）准确率 ≥ 88%，思考停顿误切率较固定 560 ms 下降 ≥ 60% |
| **A3** | 端到端延迟收益 | 高置信完整句从停口到触发 ASR ≤ 450 ms（较现 560 ms 缩短 ≥ 110 ms），且 Stage-2 超时严格受控 ≤ 250 ms |
| **A4** | 竞态与容错安全 | 判尾在途开口续说 100% 不丢字、不误切；Sidecar 随时被 `kill -9` 后听写无卡死、自动退回 560 ms |
| **A5** | 合规与分发安全 | `VoiceInputMac.app`、`dist/*.dmg`、`VoiceInputiOS.ipa` 与 `@1agents/dsh-plugin-voice-input-mac` npm 包中**零 Jev-Tiny 权重、零 CC BY-NC-SA 代码**；配置 UI 与 README 明确非商用提示 |
| **A6** | DSH 双端一致性 | DSH 插件中 WebMic 与 MacMic 模式下 `.partial` / `.draft` / `.final` 上屏与人工编辑保护无破坏 |

---

## 8. 风险与对策

| 风险 | 影响 | 对策 |
|---|---|---|
| **TTS 基准过拟合，真人停顿误判偏高** | 频繁误切或拖尾卡死 | M0 先采 ≥ 40 条真人录音校准阈值；保留中间灰区（`0.30–0.72`）退回 Silero 560 ms |
| **思考停顿延长后用户真的不说了** | 尾句多等 1.5 秒才上屏 | 引入 `secondProbeSilenceMs = 900 ms` 二次判尾；同时支持用户按停写键 / 松开按住热键立即 `flush` |
| **16 GB Mac 多模型并发内存吃紧** | 系统 swap / 卡顿 | 懒加载 + 180 s 空闲卸载 + `DispatchSource` 内存压力自动降级 |
| **CC BY-NC-SA 4.0 许可污染开源仓库** | 影响 MIT 插件与后续分发 | 权重与推理包绝不入库/不打包；`TurnDetectorProvider` 接口保持 100% 干净 MIT，支持随时换接 BSD/Apache 模型 |
| **`audio.onnx` 在更长窗口（>4s）下耗时上升** | 突破 250 ms 超时线 | 严格限定送检窗口为尾部 3.0–3.5 秒，且单次调用硬限时 250 ms |
| **中英混排技术口语判尾不准** | 英文术语结尾被误判未完或已完 | M0 评测集强制纳入 ≥ 10 条中英混排研发口语样本专项验证 |

---

## 9. 开放问题（待评审拍板）

1. **M0 真人评测音频来源**：由你亲自用 `DevAudioCapture` 录 ~40 条真实听写（覆盖短指令、思考停顿、中英技术口语），还是先由对端模型评测会话协助补录/合成带真实停顿语调的增强集？
2. **Phase 1 运行时形态确认**：同意先以「独立本地 Loopback Sidecar（`scripts/turn_daemon/`）」最快落地验证（M1–M2），等真人数据过线后再决定是否做进程内 Swift/C++ `libonnxruntime` 吗？
3. **DSH 插件的暴露粒度**：DSH 网页端是否只需在现有状态胶囊里透传 `"停顿续听中…"`（零新按钮，配置统一收口在 `VoiceInputMac` 设置窗口），还是希望在 DSH 插件 UI 里增加独立开关？
4. **备选可商用小模型同步摸底**：在推进 M0 真人集时，是否顺带用同一批真人录音横向跑一下 BSD/Apache 协议的轻量 Smart Turn 模型（如 Pipecat Smart Turn v3，~8–360 MB），作为 M4 的低内存可商用备选？
5. **续听上限与二检偏好**：`holdHangoverMs = 1.5 s` + `900 ms` 二检，是否符合你日常口述思考的停顿习惯（还是偏向放宽到 `2.0 s`）？
