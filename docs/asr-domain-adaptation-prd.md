# PRD：语音识别领域适配（开发环境数据采集与标注流水线）

| | |
|---|---|
| 文档状态 | 待评审（基调已定，开发动作待讨论） |
| 版本 | v0.1 |
| 日期 | 2026-12-14 |
| 负责人 | Scott |
| 关联文档 | [ASR 引擎选型调研](asr-engine-evaluation-2026-12.md)、[VoxRT 事实清单](research/voxrt-fact-sheet.md)、[VoxNexus 事实清单](research/voxnexus-fact-sheet.md) |

---

## 0. 一句话

让语音输入的识别结果"更符合我们的使用习惯"：先补规则、再上双引擎、必要时才微调；为此在**开发环境**建立"真实听写 → 自动标注 → 错误分布"的数据流水线，正式发布包**完全不含**录音功能。

---

## 1. 背景（为什么做这件事）

上一轮调研（[选型调研](asr-engine-evaluation-2026-12.md)）实测出三个事实：

**1.1 我们的栈已经很快，问题不在速度，在准确率**

M3 + Metal 实测：SenseVoiceSmall-Q8_0 RTF **0.015–0.054**（典型 0.016–0.023），6.3s 片段 102ms。VoxRT / VoxNexus 都比我们慢，且都没有 macOS Metal 加速——**性能不是选型理由**。

**1.2 真实痛点高度集中在"中文语境里的英文专名"**

本地 6 条基准（5 条 TTS + 1 条真实人声）加权 CER **11.65%**，英文专名保留 **10/17**：

| 正确 | SenseVoice 输出 |
|---|---|
| GitHub | git have |
| PR | TR |
| Xcode | excode |
| Provisioning Profile | provising profilefile |
| TestFlight | t flight |
| Qwen3 ASR 0.6B | que3ASR0.6B |
| iPhone 15 Pro | iphone15B |
| 灵动岛 | 灵动导 |

术语密集片段单条 CER **20.00%**。

**1.3 三种手段的实测效果**

| 手段 | 加权 CER | 专名保留 | 成本 |
|---|---|---|---|
| 现状 | 11.65% | 10/17 | — |
| **+ 拉丁乱码词典规则** | **3.52%** | — | 改一个 Swift 文件，当天 |
| 换 Qwen3-ASR 双引擎 | 4.61% | 14/17 | +1.3GB 内存，RTF 慢 5–10 倍 |

**结论：训练解决的是"未知错法"，规则解决的是"已知错法"。** 我们观察到的错误 100% 属于后者。因此数据采集的真正价值不是给已知错法做微调，而是**发现还没见过的错法**——这决定了下面第 3 节的排序。

---

## 2. 决策基调（已定，不可再讨论）

| # | 决策 | 说明 |
|---|---|---|
| D1 | **录音采集只在开发环境可用** | 通过**编译期开关**（`#if DEBUG`）实现，Release 构建**根本不编译**这段代码 |
| D2 | **正式发布包不含录音功能** | 正式包 = iOS TestFlight/App Store 包、Mac 分发包。两端都必须**验证产物中不含**采集代码 |
| D3 | **iOS 端限定开发环境** | 仅 Debug 构建（含开发签名/TestFlight 内部构建）启用 |
| D4 | **Mac 端不做隐私限制** | Mac 开发机上的 Debug 构建可自由启用；Release 包同样不含采集代码 |
| D5 | **数据只用于内部改进** | 服务对象是我们自己开发人员及内部朋友装的设备，不面向公开用户 |
| D6 | **隐私文案与 App Store 标签不动** | 因为正式包不含采集功能，"不收集、不存储、不上传"的承诺保持成立 |
| D7 | **先定基调，开发动作回头再执行** | 本文档只定方向；具体实现方案（下节标注为"待讨论"）另行评审 |

> **D1/D2 的实现要点（待讨论）**：开关必须是**编译期**条件编译，不是运行时 UserDefaults 开关——运行时开关存在正式包被误开的风险。产品内也不应出现"开始录音"这类可见入口。

---

## 3. 范围

### 3.1 本期做（按依赖顺序，顺序不可颠倒）

| 阶段 | 内容 | 依赖采集数据？ |
|---|---|---|
| **M0** | 补齐拉丁乱码热词规则 + 单测；评测集脚本 | 否 |
| **M1** | 开发环境录音采集：分段落盘 + 元数据 | — |
| **M2** | 分层标注流水线（层 0/1/2） | 依赖 M1 |
| **M3** | 跑一周采集 → **错误分布报告** | 依赖 M1+M2 |
| **M4** | 决策点：双引擎 or 微调 | 依赖 M3 |

**M0 单独可交付，且是当前性价比最高的一步**（CER 11.65% → 3.52%，零训练零开销）。

### 3.2 本期不做

- **SenseVoice 微调**（LoRA/全参）——推迟到 M4 决策点之后
- **扩词表**（把"原构工场"之类产品名塞进模型词表）——需重训 SP + 改 CTC 头 + 改上游转换脚本，收益远低于热词后处理
- **VoxRT / VoxNexus 接入**——调研已判定不替换（无 macOS 二进制 / 中文准确率持平 / 丢日韩）
- **正式环境的用户数据采集**——D2 明确排除

---

## 4. M0：词典与评测集（不依赖采集）

### 4.1 热词规则

现有 `HotwordDictionary` 内置规则全是"中文拼音 → 正确词"（`吉特哈布`→`GitHub`），但实际发生的是**拉丁字母乱码**（`git have`→`GitHub`），一条都覆盖不到。而 `DictationSessionEngine.swift:237/322` 两处已在调用 `HotwordDictionary.apply`，加规则即可生效。

新增规则类别（拟）：`latinGarbled` —— 拉丁乱码纠错。

| 规则 | 备注 |
|---|---|
| `git have` → `GitHub` | 已是 case-insensitive ASCII 匹配 |
| `excode` → `Xcode` | |
| `provising profilefile` → `Provisioning Profile` | |
| `t flight` → `TestFlight` | |
| `que3ASR0.6B` → `Qwen3 ASR 0.6B` | |
| `que3ASR` → `Qwen3 ASR` | 长键优先 |
| `iphone15B` → `iPhone 15 Pro` | |
| `sense voice` → `SenseVoice` | |
| `apple arant` → `Apple Accelerate` | |
| `web socket` → `WebSocket` | |
| `TR` → `PR` | ⚠️ 高误伤风险，需单独评估后决定是否收录 |
| `灵动导` → `灵动岛` | 已有规则，验证仍生效 |

**约束**：只收高置信度、误伤可控的规则；`apply` 已按"最长键优先 + ASCII 大小写不敏感"处理。

### 4.2 评测集

现状：只有 6 条（5 条 TTS 合成 + 1 条真实人声），样本量不足以验收任何改动。

| 要求 | 说明 |
|---|---|
| 规模 | ≥ 30 条真实听写（覆盖：术语、口音、叠字、语速、噪声、中英混排） |
| 格式 | 16kHz mono WAV + 参考文本，沿用现有 `Qwen3ASRBenchmarkTests` 的 clip 结构 |
| 划分 | **与训练集按说话人/时间分离**，避免指标虚高 |
| 指标 | 加权 CER、英文专名保留率、端到端延迟、常驻内存 |
| 工具 | 复用 `Tests/VoiceInputMacTests/Qwen3ASRBenchmarkTests.swift` 的 RTF/内存/文本打印骨架 |

---

## 5. M1：开发环境录音采集

### 5.1 落盘点（现成，无需改造管线）

`Sources/VoiceInputShared/DictationSessionEngine.swift:253`

```swift
private func enqueueUtterance(_ pcm: [Float], utteranceId: String, hadPartial: Bool)
```

- 整段 16kHz mono Float32 PCM + `utteranceId` 都在手边
- VAD 已在切段（`EnergyVAD` / `SileroVAD`），不需额外分段逻辑
- iOS 侧对应同一段，`VoiceInputIPC.swift:174` 已有 `utteranceId` 字段

### 5.2 产物规格（待讨论）

| 项 | 规格 |
|---|---|
| 音频 | 16kHz mono PCM → 16-bit WAV（32KB/s；5s 段约 160KB） |
| 元数据 | `utteranceId`、UTC 时间戳、时长、ASR 原文、引擎/后端（Metal/CPU）、模型名与哈希、App 版本、构建配置（Debug/Release） |
| 目录（Mac） | `~/Library/Application Support/VoiceInputMac/dev-capture/YYYY-MM-DD/<utteranceId>/{audio.wav,meta.json}` |
| 目录（iOS） | App 容器 `Library/Application Support/…/dev-capture/`；**键盘扩展不落盘**，只在宿主 App 进程落盘 |
| 保留策略 | 默认 7 天滚动过期；标注完成后可归档为数据集（**不进 Git**） |
| 采集开关 | 编译期 `#if DEBUG`（待讨论具体实现） |

### 5.3 构建安全验证（对应 D2）

Release 产物必须**验证**不含采集代码：

- 编译期：采集代码整段在 `#if DEBUG` 内，Release 根本不编译
- 产物检查：对 Release 二进制执行 `strings` 检索标记串（如 `dev-capture`）与符号名，命中即失败
- 落地位置：iOS 发布流水线（`make ios-ipa` / `release-dmg` / TestFlight 发布脚本）与 Mac 打包脚本各加一道检查

---

## 6. M2：分层标注流水线

### 6.1 四层取信

| 层 | 来源 | 性质 | 成本 | 是否需要音频 |
|---|---|---|---|---|
| **层 0** | 用户手动纠正 = (音频, 用户改后文本) | **真值，精度 100%** | 零，`CorrectionCollector` 已在收 `rawASR→modelOut→userFinal`，只差把对应音频一起存 | 是 |
| **层 1** | 多引擎一致性投票：SenseVoice（CTC，无 LM）vs Qwen3-ASR（自回归） | 伪标签，高置信 | 全本地跑，零隐私成本 | 是 |
| **层 2** | LLM 语义裁决：只裁决层 1 不一致的样本 | hard example，信息量最大 | 可本地（DGX `8086` 有 tqLLM Flash-Next；本机 `llama-server`） | 否 |
| **层 3** | 错误聚类 → 新热词规则 | 规则更新 | 零，`suggestedHotwords` 已在做 | 否 |

**关键点**：**"识别错"不是训练标签**。训练需要的是 (音频 → 正确文本)。层 0 直接给出真值；层 1 用一致性给伪标签；层 2 让 LLM **同时产出修正文本**并给置信度，只有高置信修正才进入训练集。

### 6.2 输出格式

统一 JSONL，**直接采用 FunASR 微调格式**（闭环到 M4 的微调输入）：

```json
{"key": "…", "text_language": "<|zh|>", "emo_target": "<|NEUTRAL|>",
 "event_target": "<|Speech|>", "with_or_wo_itn": "<|withitn|>",
 "target": "帮我把 GitHub 上面那个 PR 合并到 main 分支",
 "source": "…/audio.wav", "target_len": 18, "source_len": 240}
```

FunASR 的 `sensevoice2jsonl` 可由 `train_wav.scp` / `train_text.txt` / 语言 / 情感 / 事件标签直接生成该格式。

### 6.3 层 2 的裁决提示要点

- 输入只需**识别文本 + 上下文**，**不需要音频** → 音频可 100% 留在本机
- 判定维度：语义是否成立、专名是否被音译（如 `git have`）、数字/单位是否被 ITN 改错
- 输出：修正文本 + 置信度（高/中/低），只有"高"进入训练集，"中"留待人工，"低"丢弃
- 参考我们自己的用词习惯：`raw_wechat` 导出可作为"我们的用词"参考（注意 domain mismatch：微信是**写**的，识别处理的是**说**的）

---

## 7. M3：一周采集的目标与判读

**目标不是攒训练集，是摸清"词典修完之后还剩什么错"。**

| 指标 | 预期 |
|---|---|
| 有效样本量 | 单说话人 700–2000 条/周（一天 100–300 段）；窄域热词微调 500–1000 条即够 |
| 说话人多样性 | ⚠️ **主要风险**：单人语料会让模型过拟合到个人音色/口音/麦克风链，且评测集同源 → 指标虚高、泛化掉 |
| 错误分布 | 按错误类型分桶：专名音译 / 数字 ITN / 叠字丢失 / 口音 / 噪声 / 领域词汇 |
| 结论 | 决定走双引擎还是微调 |

**多样性对策（待讨论）**：拉多说话人（内部朋友装 Debug 版录几天）、或公开中文语料打底 + 我们的数据做窄域适配、评测集按说话人/时间与训练集分离。

---

## 8. M4：决策点

M3 报告出来后，按剩余错误分布选择：

| 情形 | 选择 | 依据 |
|---|---|---|
| 剩余错误以**专名**为主 | **双引擎**（SenseVoice 快 + Qwen3-ASR 准） | 零训练，实测 4.61%，代价 +1.3GB 内存、RTF 慢 5–10 倍 |
| 剩余错误以**口语/叠字**为主 | 评估 Qwen3-ASR 单引擎 | 实测 4.61%，但内存是 SenseVoice 的 4.8 倍 |
| 剩余错误**分散且不可规则化** | **SenseVoice 微调** | 链路已验证可行：Colab 全参微调 → `convert-sensevoice.py` → F32 GGUF → `transcribe-quantize` → Q8_0 → App 零改动 |

**微调链路的已知约束**（供 M4 备查）：
- converter 要求 `model.pt` **全 F32**（非 F32 直接 RuntimeError）
- `config.yaml` / `am.mvn` / SP BPE 需随目录一并提供（微调不动前端与分词器，沿用原版）
- 架构不变（encoder/CTC 头张量名与形状不动）→ App 侧零改动，只换 `~/.transcribe_models/` 里的文件名
- LoRA 需先 merge 回基础权重再导出；官方 `finetune.sh` 默认全参 + `use_deepspeed=false`

---

## 9. 验收标准

| # | 标准 | 判定 |
|---|---|---|
| A1 | Release 产物不含采集代码 | iOS/Mac 发布流水线各加 `strings` 检查，命中标记即失败 |
| A2 | M0 后基准加权 CER ≤ 4% | 现状 11.65% → 词典版 3.52% |
| A3 | 评测集 ≥ 30 条真实听写，且与训练集分离 | 评测脚本产出可复现报告 |
| A4 | 一周采集 ≥ 500 条有效样本，错误分布报告成文 | M3 报告 |
| A5 | 隐私文案、App Store 隐私标签、`PrivacyInfo.xcprivacy` **零改动** | 因为正式包不含采集功能 |
| A6 | 正式包无任何"录音/采集"可见入口 | 人工走查 |

---

## 10. 风险与对策

| 风险 | 影响 | 对策 |
|---|---|---|
| 正式包误含采集代码 | 违反 D6 隐私承诺 | 编译期开关 + 产物 `strings` 检查（A1） |
| 单说话人过拟合 | 泛化下降，指标虚高 | 评测集说话人分离；拉多说话人；或公开语料打底 |
| 采集数据含敏感内容 | 隐私与合规风险 | 音频 100% 留本机；标注只送文本；数据集目录不进 Git；7 天滚动过期 |
| LLM 裁决误标 | 污染训练集 | 分层取信 + 置信度过滤 + 抽样人工复核 |
| 微调后精度反而下降 | 白干一周 | M4 前不训练；先双引擎对照；保留原始 GGUF 可秒级回滚 |
| 词典误伤 | 正常词被改错 | 只收高置信规则；`TR`→`PR` 等高风险规则单独评估 |

---

## 11. 开放问题（下次评审逐条过）

1. **采集开关的实现形态**：`#if DEBUG` + SwiftPM 配置，还是用独立 scheme？Mac/iOS 是否共用一个 flag？
2. **iOS 键盘扩展要不要也采集**：扩展进程空间受限，且 iOS 侧 ASR 走 CPU+Accelerate（`preferCPUOnly=true`），识别质量与 Mac 不同，是否会造成数据分布不一致？
3. **层 0 的音频留存**：用户纠正是否同时留音频（要留才有真值），留多久
4. **层 2 的裁决模型**：DGX `8086` 的 tqLLM Flash-Next，还是本机 `llama-server`
5. **说话人多样性**：内部朋友装 Debug 版录几天？能否公开数据集补齐？
6. **M4 判据的量化门槛**：剩余错误降到多少才值得开微调
7. **数据集归档格式**：是否直接落 FunASR jsonl（§6.2），还是保留中间层再转换

---

## 12. 决策记录

| 日期 | 决策 |
|---|---|
| 2026-12-14 | 录音采集**只在开发环境**使用，编译期开关，正式包不打包（D1/D2） |
| 2026-12-14 | iOS 端限定开发环境；Mac 端不做隐私限制（D3/D4） |
| 2026-12-14 | 数据仅服务内部开发人员与朋友，不面向公开用户（D5） |
| 2026-12-14 | 先定基调，开发动作另行评审后执行（D7） |
| 2026-12-14 | 不替换 ASR 引擎（VoxRT 无 macOS 构建；VoxNexus 中文持平且丢日韩/丢 Metal） |
