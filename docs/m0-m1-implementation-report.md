# VoiceInputMac M0 & M1 实现与验收报告

日期：2026-12-14  
对应 PRD：[docs/asr-domain-adaptation-prd.md](asr-domain-adaptation-prd.md)  
范围：M0（拉丁乱码热词词典）+ M1（开发环境编译期录音采集）

---

## 1. 改动的文件清单

仅列出本次任务新增或修改的文件（工作区未提交，未触碰 `docs/privacy.html`、`docs/app-store-*.md`、`*.xcprivacy`、`Info.plist` 及 `vendor/`）：

| 文件 | 操作 | 改了什么、为什么 |
|---|---|---|
| `Sources/VoiceInputShared/HotwordDictionary.swift` | 修改 | 在 `HotwordPresetCategory` 新增 `.latinGarbled`（displayName `"英文术语纠错"`），收录 13 条拉丁乱码纠错规则；因设置页与 `PolisherConfig` 均通过 `HotwordPresetCategory.allCases` 枚举与默认启用，macOS/iOS 均自动接通且无重复键。 |
| `Tests/VoiceInputMacTests/PolishEnhancementsTests.swift` | 修改 | 新增 `testLatinGarbledPresetRulesLongestFirstCaseInsensitiveAndNoDuplicates`，覆盖 M0 全部新规则、最长键优先、ASCII 大小写不敏感、中文键原样匹配、无重复键、默认启用、以及高风险 `TR` 不误改。 |
| `Tests/VoiceInputMacTests/Qwen3ASRBenchmarkTests.swift` | 修改 | 新增 `testM0HotwordCERComparison`（沿用 `RUN_QWEN3_ASR_BENCH=1` 开关），对 SenseVoice Metal 与 CPU+AMX 后端输出逐条对比 RAW / 旧词典 / M0 词典 CER，并断言加权 CER ≤ 4.0%。 |
| `Sources/VoiceInputShared/DevAudioCapture.swift` | 新增 | 整文件置于 `#if DEBUG ... #endif` 内的开发环境录音采集模块，异步串行落盘 16kHz mono 16-bit PCM WAV 与 `meta.json`（含模型文件流式 SHA-256 缓存），启动时仅清理本模块创建（带 `.dev-capture-managed` 标记）且超过 7 天的 UTC 日期目录，并屏蔽 `.appex` 扩展与 `XCTest` 默认落盘。 |
| `Sources/VoiceInputShared/DictationSessionEngine.swift` | 修改 | 在 `#if DEBUG` 块内挂载 `devAudioCapture`，于 `enqueueUtterance` 完成 ASR 推理后异步记录原始 `pcm` 与 `rawASR`；Release 构建完全不编译相关代码。 |
| `Tests/VoiceInputMacTests/DevAudioCaptureTests.swift` | 新增 | 整文件置于 `#if DEBUG` 内的 M1 单测与集成测试，验证 WAV 头部/样本数、`meta.json` 字段、7 天滚动清理且不误删外部目录、目录不可写容错，以及经由 `DictationSessionEngine` 的真实 WAV 端到端落盘与失败不影响听写主流程。 |
| `scripts/verify_no_dev_capture.sh` | 新增 | Release 产物安全门禁脚本（落地 PRD 决策 D2），使用 `strings -a` 检查二进制中不得出现 `dev-capture` / `DevAudioCapture` / `.dev-capture-managed` / `voice.input.dev-capture`，命中即非零退出。 |
| `Makefile` | 修改 | 在 `app` 目标（`CONFIG=release` 时）及 `ios-ipa` 目标中接入 `scripts/verify_no_dev_capture.sh` 检查。 |
| `scripts/publish_testflight.sh` | 修改 | 在 iOS Release `.xcarchive` 生成后接入 `scripts/verify_no_dev_capture.sh`，同时检查 `VoiceInputiOS` 与 `VoiceInputKeyboard` 二进制。 |
| `docs/m0-m1-implementation-report.md` | 新增 | 本验收报告。 |

---

## 2. M0 验收数字

复现命令：

```bash
RUN_QWEN3_ASR_BENCH=1 swift test --disable-sandbox --filter testM0HotwordCERComparison
```

归一化口径（与既有基准一致）：去除所有空白与中英文标点、转小写，按字符计算 Levenshtein CER；`01_real_fixture` 为无标准参考文本的真实人声样本（不计入 CER 分母，已确认 M0 规则对其无任何误改）。

### 2.1 SenseVoice-Q8_0 (Metal，macOS 默认后端) 每片段 CER 前后对照

| 片段 | 参考字数 | 现状 RAW CER（编辑距离） | 既有 3 类词典 CER | **M0 后 CER（编辑距离）** | 变化（RAW → M0） |
|---|---:|---:|---:|---:|---:|
| `02_short_zh` | 23 | 4.35% (1) | 4.35% (1) | **4.35% (1)** | 0.00 pt（口语词「嗯」漏识别） |
| `03_mid_bilingual_tech` | 80 | 11.25% (9) | 11.25% (9) | **0.00% (0)** | **-11.25 pt** |
| `04_mid_terms_names` | 80 | 20.00% (16) | 20.00% (16) | **2.50% (2)** | **-17.50 pt**（仅剩 `TR`→`PR` 与 `3`→`三`） |
| `05_long_15s` | 135 | 11.11% (15) | 10.37% (14) | **6.67% (9)** | **-4.44 pt**（剩余均为中文数字 vs 阿拉伯数字 ITN 差异） |
| `06_accent_tw` | 51 | 3.92% (2) | 1.96% (1) | **1.96% (1)** | **-1.96 pt**（既有 `灵动导`→`灵动岛` 生效，剩句首「呃」） |
| **加权合计** | **369** | **11.65% (43)** | **11.11% (41)** | **3.52% (13)** | **-8.13 pt（达成 PRD A2 ≤ 4%）** |

> 说明：任务描述中提到"片段 04 从 20.00% 降到 1.25%"对应收录 `TR`→`PR` 的情形（仅剩 `3` vs `三` 1 字，1/80 = 1.25%，加权 CER 会变为 12/369 = 3.25%）。按要求不收录高风险 `TR`→`PR` 后，片段 04 为 2/80 = **2.50%**，加权 CER 精确为 13/369 = **3.52%**（与 PRD 预期完全一致）。

### 2.2 SenseVoice-Q8_0 (CPU+AMX，iOS 后端同族) 对照

| 指标 | RAW | 既有 3 类词典 | **M0 后** |
|---|---:|---:|---:|
| `03_mid_bilingual_tech` | 12.50% (10) | 12.50% (10) | **0.00% (0)**（实测 CPU+AMX 将 `Qwen3 ASR 0.6B` 输出为 `qui3ASR0.6B`，已补充 `qui3ASR0.6B` / `qui3ASR` 规则） |
| **加权合计（369 字）** | **11.92% (44)** | **11.38% (42)** | **3.52% (13)** |

### 2.3 英文专名保留率

跨片段 `03`/`04`/`05` 共计 14 个英文专名短语（按词粒度对应基线 17 项口径）：

| 统计口径 | 现状 RAW | **M0 后** | 剩余未命中 |
|---|---:|---:|---|
| 英文专名保留率（基线 17 项口径） | 10 / 17 (58.8%) | **16 / 17 (94.1%)** | 仅 `PR`（输出为 `TR`） |
| 14 个完整英文专名短语（严格大小写与空格） | 2 / 14 (14.3%) | **13 / 14 (92.9%)** | 仅 `PR`（其余 `Qwen3 ASR 0.6B`、`SenseVoice`、`Metal`、`Apple Accelerate`、`WebSocket`、`JSON`、`GitHub`、`main`、`Xcode`、`Provisioning Profile`、`TestFlight`、`iPhone 15 Pro`、`Qwen3 ASR` 全部精确命中） |
| 中文专名（`张晓峰`、`一芥伙伴`、`灵动岛`） | 1 / 3 (33.3%) | **3 / 3 (100%)** | 无 |

### 2.4 高风险规则 `TR` → `PR` 评估结论

**结论：不收录。**

1. **当前匹配机制会造成大面积子串破坏**：`HotwordDictionary.apply` 对含 ASCII 字母的规则执行无词边界的大小写不敏感子串替换（`replacingOccurrences(of:with:options:.caseInsensitive)`）。一旦收录 `TR` → `PR`，所有包含 `tr` 字母组合的正常英文词都会被破坏，例如：`string` → `sPRing`、`true` → `PRue`、`try` → `PRy`、`struct` → `sPRuct`、`control` → `conPRol`、`trace` → `PRace`、`transcribe` → `PRanscribe`、`entry` → `enPRy`、`extra` → `exPRa`、`Ultra` → `UlPRa`。
2. **即便加词边界仍有真实缩写误伤**：独立 `TR` 也是常见合法缩写（HTML `<tr>` 标签、Technical Report、Transaction、Trace、土耳其 ISO 代码 `TR`）。
3. **收益/风险比极差**：省下 1 个字符（加权 CER 3.52% → 3.25%）却破坏开发场景中极高频的英文技术词汇，违反「只收高置信度、误伤可控规则」原则。`TR`→`PR` 这类依赖上下文语义消歧的错误应留给后续润色 LLM 或 M4 决策（双引擎/微调）处理。

---

## 3. M1 验收证据

### 3.1 Debug 下端到端落盘验证

通过 `swift test --disable-sandbox --filter DevAudioCaptureTests`（4/4 通过），使用真实 16kHz 单声道 WAV（`/tmp/asr_bench/02_short_zh.wav`）经由 `DictationSessionEngine.handleAudioSnapshot` 触发 `enqueueUtterance` 实际落盘，并验证了目录不可写（以常规文件阻塞路径）时听写主流程仍正常产出最终文本。

生成的文件树结构（以 `rootDirectory` 为根）：

```text
<rootDirectory>/
└── 2026-12-14/
    ├── .dev-capture-managed
    └── A5C386A3-0EF4-4F7D-9A7A-35A9ADE9357C/
        ├── audio.wav          (201,576 bytes; 44B header + 16kHz mono 16-bit PCM)
        └── meta.json
```

实测生成的 `meta.json` 样例（来自 `DevAudioCaptureTests.testDictationSessionEngineCapturesInDebugAndSurvivesCaptureFailure`）：

```json
{
  "appVersion" : "27.2 (25435)",
  "backend" : "MTL0",
  "buildConfiguration" : "Debug",
  "channels" : 1,
  "durationSeconds" : 6.298,
  "engine" : "transcribe.cpp",
  "modelFileName" : "SenseVoiceSmall-Q8_0.gguf",
  "modelSHA256" : "6c759ee4c9748c9b3f7a5a60ca74f0f7e685fb9d45d1378fce7cfd62f59adf29",
  "platform" : "macOS",
  "rawASR" : "那个你帮我查一下明天去上海的航班大概几点起飞。",
  "sampleRate" : 16000,
  "timestampUTC" : "2026-12-14T03:43:51.664Z",
  "utteranceId" : "A5C386A3-0EF4-4F7D-9A7A-35A9ADE9357C"
}
```

> 注：单测中 `appVersion` 为 `xctest` 宿主进程 Bundle 版本（`"27.2 (25435)"`）；实际运行 `VoiceInputMac.app` / `VoiceInputiOS.app` 时自动读取各自 `Info.plist` 中的 `CFBundleShortVersionString` 与 `CFBundleVersion`。

### 3.2 Release 产物 0 命中检查（macOS + iOS）

#### macOS Release（`make app`）

命令：

```bash
make app SWIFT_FLAGS="--disable-sandbox --configuration release --scratch-path $(pwd)/.build"
```

输出节选（含 `Makefile` 自动执行的 `verify_no_dev_capture.sh` 门禁）：

```text
Build complete! (54.77秒)
...
/Users/scott/Documents/01-开发项目/1agents/apps/voice_input_mac/VoiceInputMac.app
OK: 0 dev-capture matches in /Users/scott/Documents/01-开发项目/1agents/apps/voice_input_mac/VoiceInputMac.app/Contents/MacOS/VoiceInputMac
prune: kept one release product set; scratch now 979M
```

独立 `strings` 与 `nm` 复核命令与输出：

```bash
strings -a VoiceInputMac.app/Contents/MacOS/VoiceInputMac | grep -E 'dev-capture|DevAudioCapture|\.dev-capture-managed|voice\.input\.dev-capture' | wc -l
# 输出: 0

nm -a VoiceInputMac.app/Contents/MacOS/VoiceInputMac 2>/dev/null | grep -i 'DevAudioCapture' | wc -l
# 输出: 0
```

#### iOS Release（`VoiceInputiOS` + `VoiceInputKeyboard` + `VoiceInputLiveActivity`）

命令：

```bash
python3 scripts/generate_ios_xcodeproj.py && \
xcodebuild -project iOS/VoiceInputiOS.xcodeproj -scheme VoiceInputiOS \
  -configuration Release -destination 'generic/platform=iOS' \
  -derivedDataPath tmp/ios-release-verify build CODE_SIGNING_ALLOWED=NO

./scripts/verify_no_dev_capture.sh \
  tmp/ios-release-verify/Build/Products/Release-iphoneos/VoiceInputiOS.app/VoiceInputiOS \
  tmp/ios-release-verify/Build/Products/Release-iphoneos/VoiceInputiOS.app/PlugIns/VoiceInputKeyboard.appex/VoiceInputKeyboard \
  tmp/ios-release-verify/Build/Products/Release-iphoneos/VoiceInputiOS.app/PlugIns/VoiceInputLiveActivity.appex/VoiceInputLiveActivity

nm -a tmp/ios-release-verify/Build/Products/Release-iphoneos/VoiceInputiOS.app/VoiceInputiOS 2>/dev/null | grep -i 'DevAudioCapture' | wc -l
```

输出：

```text
** BUILD SUCCEEDED **
OK: 0 dev-capture matches in tmp/ios-release-verify/Build/Products/Release-iphoneos/VoiceInputiOS.app/VoiceInputiOS
OK: 0 dev-capture matches in tmp/ios-release-verify/Build/Products/Release-iphoneos/VoiceInputiOS.app/PlugIns/VoiceInputKeyboard.appex/VoiceInputKeyboard
OK: 0 dev-capture matches in tmp/ios-release-verify/Build/Products/Release-iphoneos/VoiceInputiOS.app/PlugIns/VoiceInputLiveActivity.appex/VoiceInputLiveActivity
       0
```

### 3.3 全量单元测试结果

```bash
swift test --disable-sandbox
# Executed 158 tests, with 2 tests skipped (RUN_QWEN3_ASR_BENCH=1 gated benchmarks) and 0 failures
```

---

## 4. 已知限制与未完成项

1. **iOS 侧交付情况**：**已通过共享 `VoiceInputShared` 同步交付**。`VoiceInputiOS` 宿主 App 直接复用 `DictationSessionEngine`，因此在 Debug 构建下自动落盘至 App 容器的 `Library/Application Support/VoiceInputiOS/dev-capture/YYYY-MM-DD/<utteranceId>/`。键盘扩展 `VoiceInputKeyboard` 本身不链接 `VoiceInputShared`，且 `DevAudioCapture.defaultIfHostApp()` 额外检查 `Bundle.main.bundlePath.hasSuffix(".appex")`，双重确保扩展永不落盘。限制：本机无已连接的 iOS 真机执行 Debug 实机录音测试，本次仅完成了 iOS Release 构建与二进制 0 命中验证。
2. **既有老用户的 `UserDefaults` 热词类别配置**：按要求保持与既有三个类别完全一致的默认启用方式（`HotwordPresetCategory.allCases`）。新安装用户以及从未修改过内置类别开关的老用户会自动启用 `.latinGarbled`；若老用户此前已持久化保存了旧的 3 项数组 `["appleAndDevices", "devAndAI", "brandAndProduct"]`，则需在设置页手动勾选「英文术语纠错」（未擅自做破坏性 UserDefaults 迁移）。
3. **7 天滚动清理的边界情况**：
   - 仅在 `DevAudioCapture` 初始化（App 启动）时触发一次清理，不会在 App 连续运行跨越午夜时后台定时清理。
   - 按 UTC `YYYY-MM-DD` 粒度判断（`entryDate < todayUTC - 7 days`），保留最近 7 个完整 UTC 自然日 + 当天（即恰好 7 天前的目录保留，8 天前删除）。
   - 只删除同时满足「是普通目录（非符号链接）+ 名称严格匹配 `YYYY-MM-DD` + 含 `.dev-capture-managed` 标记文件」的目录，确保绝不误删用户手工放入的目录或非本模块创建的目录。
4. **仅实现 M0 与 M1**：未涉及 M2（分层标注）、M3（一周采集分析）、M4（双引擎/微调），未生成或提交任何真实用户录音，未修改任何隐私文档与 `.xcprivacy` / `Info.plist`。

---

## 5. 所做的假设与判断

1. **落盘原始 `pcm` 而非增益归一化后的 `normalized`**：`enqueueUtterance` 先对 `pcm` 执行 `AudioGainNormalizer.normalizeForASR(pcm)` 再送入 ASR。采集落盘保存的是 VAD 切段后的原始 16kHz mono `pcm`，保留原始麦克风声学特征供后续评估/微调复现完整前端管线。
2. **补充 `qui3ASR0.6B` / `qui3ASR` 两条规则**：在运行 M0 基准时实测 SenseVoice CPU+AMX（iOS 后端同族）将 `Qwen3 ASR 0.6B` 识别为 `qui3ASR0.6B`（而 Metal 后端为 `que3ASR0.6B`）。由于 `qui3ASR` 无任何正常词碰撞风险，一并收录进 `.latinGarbled`，使 Metal 与 CPU+AMX 两端加权 CER 均降至 `3.52%`。
3. **在 `defaultIfHostApp()` 中跳过 `XCTest` 运行环境**：避免日常跑 `swift test` 时向宿主机的 `~/Library/Application Support/VoiceInputMac/dev-capture/` 写入垃圾文件；单测通过显式注入临时 `rootDirectory` 验证完整采集逻辑。
4. **模型 SHA-256 流式计算与内存缓存**：对 241 MB 的 GGUF 模型采用 1 MB 分块流式 `CryptoKit.SHA256` 并按 `(resolvedPath, fileSize, mtime)` 缓存在 `ioQueue` 中，整个 I/O 链路完全脱离 `transcribeQueue` 与主线程，对听写延迟零影响。
5. **未在 `Makefile` 强行硬编码 `--disable-sandbox`**：遵循最小改动原则，保持 `Makefile` 原有 `SWIFT_FLAGS` 定义，仅在 `app`（`CONFIG=release`）与 `ios-ipa` 中追加 `verify_no_dev_capture.sh` 校验；在本机沙箱受限环境下执行 `make app` 时通过 `SWIFT_FLAGS="--disable-sandbox ..."` 传入。
