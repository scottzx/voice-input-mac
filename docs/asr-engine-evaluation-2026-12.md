# ASR 引擎选型调研：VoxRT / VoxNexus vs 我们当前的 SenseVoice 栈

调研日期：2026-12-14 ｜ 机型：Apple M3 (Mac15,12, 8 核) ｜ 全部数据为本机实测或官方一手来源

---

## 0. 结论

**不替换。** 三条理由，按重要性排序：

1. **VoxRT 在 macOS 上根本跑不起来。** 它发布的 `VoxrtAsrNative.xcframework` 只有 iOS 两个切片，没有 `macos-arm64`；运行时 Rust 源码未公开，无法自行编译；README 里 macOS 一栏写的是"Coming soon"。而且 v1 只有英文，中文连路线图都没进。
2. **VoxNexus 开源权重的中文准确率与我们持平，没有任何速度优势。** 它的中文 CER 11.35%（离线）vs SenseVoiceSmall 11.54%，只赢 0.19 个点；换成流式反而差 1.2 个点。同时它丢日韩、丢 Metal 加速、首词延迟多约 1 秒。
3. **我们现在的栈已经比它们都快。** 实测 SenseVoice + Metal 在 M3 上 RTF 0.015–0.054（典型 0.016–0.023），比 VoxNexus 在同款 Apple Silicon 上的 CPU 数字（0.0323）还快 1.5–2 倍，比 VoxRT 在 iPhone 13 Pro Max 上的手机数字（0.08–0.10）快 4–6 倍。"性能超 Whisper 40 倍"这个说法对我们没有意义——我们本来就在 Whisper 之上，且领先得更多。

**真正值得做的动作在别处**：把已在本地模型库里的 **Qwen3-ASR-0.6B** 做成 macOS 端的"可选高精度引擎"。实测它把中文夹英文技术术语的 CER 从 11.65% 压到 4.61%，英文专名保留率 10/17 → 14/17。代价是内存 +1.3 GB、RTF 慢 5–10 倍，适合作为手动切换的高精度档，而不是替换默认引擎。

---

## 1. 先纠偏：VoxNexus 和 VoxRT 是两个不同的东西

你提到的是"Voxnexus 端测推理引擎 VoxRT"，这其实把两个主体混在了一起，而**它们互相之间没有技术关系**：

| | **VoxNexus** | **VoxRT** |
|---|---|---|
| 是什么 | 一家公司（voxnexus.ai），做端侧语音模型 + 推理引擎 | 另一家公司的推理运行时产品（voxrt.com，GitHub 组织 `VoxRT`） |
| 引擎 | `VoxNexus-sherpa-mnn`（基于 alibaba/MNN 3.6.2 + sherpa-mnn），Apache-2.0 | 自研 Rust 内核，**源码未公开**，只有闭源二进制 |
| 模型 | 开源权重 ASR（zh 28M / en 24M）+ MT 0.6B，另有闭源 36 语言商业 SDK | NVIDIA NeMo `stt_en_fastconformer_hybrid_medium_streaming_80ms`（32M，CC-BY-4.0） |
| 平台 | Android / iOS / **macOS** / Windows / Linux 都有 | Android / iOS / Linux（x86_64 + aarch64），**没有 macOS** |

官网 [voxnexus.ai](https://www.voxnexus.ai) 和 [voxrt.com](https://voxrt.com) 之间没有任何关联声明。两边 GitHub 组织也不互通（`VoxNexusAI` vs `VoxRT`）。

**"超 Whisper 40 倍"这句话，两边官网都没有。** 见第 2 节。

---

## 2. "性能超 Whisper 40 倍" 的出处核查

结论：**查不到这个口径，且它不是这两家自己的说法。**

- `voxrt.com` 全站 30 个页面、全部仓库 README、HF 模型卡、2026-10 的 Wayback 快照里都**没有**"40x faster than Whisper"。站内仅有的两个"40"是"Moonshine ≈ 40× Cheetah 的算力"和"比 Cheetah 少 40% 词错"。
- `voxnexus.ai` 博客里也没有 40 倍的说法。它给的口径是：旗舰机上 10 秒音频"不到 0.1 秒"（RTF < 0.01），2GB 的 TECNO POP 7 上"10 秒音频约 1 秒"（RTF ≈ 0.1），"首个词约 0.8 秒出现"。
- VoxRT 官网真正发布的对比是：whisper.cpp `base.en` 在 SD662 上 **估算** RTF ≈ 1.82（A15 上 ≈ 0.29），VoxRT 实测 0.30 / 0.08–0.10 → 隐含 **约 6 倍 / 约 3 倍**。而且 VoxRT 自己的方法论页面写明：竞品的移动端 RTF 是**按 Geekbench 跑分从桌面 Core-Hour 数据缩放出来的估算值**，"我们自己没有测过"，"不存在第三方独立基准"。

所以即使按最宽松的口径，这个"40 倍"也大概率来自第三方转述或社交媒体，且对比基准被换过（拿 32M 的流式 FastConformer 对比 809M 的 large-v3-turbo，比参数规模本身就不公平）。**建议不要把它当作选型依据。**

---

## 3. 我们当前的 ASR 栈（实测基线）

**栈**：`SenseVoiceSmall-Q8_0.gguf`（241 MB，234M 参数，Alibaba FunAudioLLM，中英日韩 + 情感/事件标签）
→ `transcribe.cpp`（ggml/Metal）→ VAD 分段 → 清洗 → 粘贴。模型常驻，识别按段（utterance）离线跑，不流式。
稳定流式前缀靠 `StableStreamingPrefix`（LocalAgreement-2）在非流式模型上模拟。

### 3.1 性能（App 内实测，`Qwen3ASRBenchmarkTests`，M3 Metal）

| 后端 | 模型加载 | 常驻内存增量 | RTF 范围 | 6.3s 片段耗时 | 31.1s 片段耗时 |
|---|---|---|---|---|---|
| **SenseVoice (Metal)** | 13.6 s（首次编译 Metal 管线，一次性） | **+276 MB** | **0.015–0.054** | 102 ms | 703 ms |
| SenseVoice (CPU+AMX) | 0.7 s | +234 MB | 0.068–0.122 | 769 ms | 2874 ms |
| Qwen3-ASR-0.6B (Metal) | 1.8 s | **+1337 MB** | 0.091–0.216 | 1361 ms | 3342 ms |
| Qwen3-ASR-0.6B (CPU+AMX) | 1.2 s | +1330 MB | 0.213–0.271 | 1342 ms | 7096 ms |

> 注：走 CLI（`1transcribe`）时每进程有约 12 s 的 Metal 管线编译固定开销，会把短音频的"加速比"压到 0.1–0.6x——那是测量假象，不是 App 内的真实延迟。App 内模型常驻，稳态 RTF 就是上表的 0.016–0.023。

### 3.2 准确率（本地 6 条片段，5 条 TTS + 1 条真实人声，按字符算 CER）

| 片段 | SenseVoice | Qwen3-ASR-0.6B |
|---|---|---|
| 02 短中文 | 4.35% | 4.35% |
| 03 中英混合技术语 | 11.25% | 8.75% |
| 04 术语+人名（GitHub/PR/Xcode/Provisioning Profile/TestFlight） | **20.00%** | **0.00%** |
| 05 长句（iPhone 15 Pro/五百万毫秒等） | 11.11% | 5.93% |
| 06 台湾腔 | 3.92% | 1.96% |
| **加权合计** | **11.65%** | **4.61%** |
| 英文专名保留率 | 10/17 | 14/17 |

SenseVoice 的失败模式很集中：**中文语境里的英文专名会被音译毁掉**——
`GitHub`→`git have`、`PR`→`TR`、`Xcode`→`excode`、`Provisioning Profile`→`provising profilefile`、`TestFlight`→`t flight`、`Qwen3 ASR 0.6B`→`que3ASR0.6B`、`灵动岛`→`灵动导`。

这恰恰是技术用户的高频场景，也是我们最该优化的地方。

> 样本量小（6 条，其中 5 条是 TTS 合成、中文音色念英文本身不自然），仅作方向性参考，不能替代正式测试集。

---

## 4. 逐项对比

| 维度 | 我们现在（SenseVoice + transcribe.cpp Metal） | VoxRT v1 | VoxNexus 开源权重（zh-28M） |
|---|---|---|---|
| **macOS 可用** | ✅ 原生，Metal 加速 | ❌ **无 macOS 二进制**，运行时闭源无法自编译 | ✅ 有 macOS arm64 预编译 SDK（v0.1.1，6.39 MiB） |
| **中文** | ✅ 中英日韩 | ❌ v1 仅英文，中文不在路线图 | ⚠️ 仅 zh + en |
| **GPU 加速** | ✅ Metal | ❌ 纯 CPU：二进制里零 Metal/CoreML/ANE 符号 | ❌ `MNN_METAL=OFF`，纯 CPU |
| **实测 RTF** | **0.015–0.054**（M3 Metal） | 0.08–0.10 iPhone 13 PM / 0.30 SD662 | 0.0323 zh（Apple Silicon，CPU）；手机 0.01–0.39 |
| **常驻内存** | +276 MB | ~150 MB 稳态 + 61 MB 模型 | 99.9–129.5 MB |
| **首字延迟** | 段落级 100–275 ms | 流式，80 ms look-ahead | **首词约 0.8–1.16 s** |
| **模型体积** | 241 MB | 61 MB (fp16) | 26–28 MB (int8) |
| **架构** | 非自回归（SenseVoice） | RNN-T + CTC 双解码器（FastConformer 32M） | 流式 Zipformer + 无状态预测器 + RNN-T joiner，0.96 s chunk |
| **中文准确率** | 11.54%（Open VN zh） | — | **11.35% 离线 / 12.76% 流式**（Open VN zh） |
| **英文准确率** | 14.19%（Open VN en） | 3.267% WER（LibriSpeech test-clean） | 11.81%（Open VN en） |
| **情感/事件标签** | ✅ 有 | ❌ 无 | ❌ 无 |
| **许可** | Apache-2.0 / MIT 友好 | 运行时免费商用无费用；权重 CC-BY-4.0（NVIDIA 署名）；二进制不可改、不可逆向 | Community License 1.0：注册后免费商用，但需 "Powered by VoxNexus" 署名、随附许可与 NOTICE、衍生模型名须含 VoxNexus |
| **接入成本** | 0 | 需另写 16 kHz 单声道 + 麦克风管道 | 新增 MNN C/C++ 运行时 + 约 933 行 Swift 桥接 + 自建通用 xcframework + HF 门控权重下载 |

**VoxNexus 的许可条款值得单独说明**：它其实比想象中宽松——Community License 1.0 明确"无需费用"、无 MAU 上限、无收入上限、无按设备计费，官网注册即刻生效。但**不是** Apache/MIT：必须署名、必须随附许可文件、衍生模型命名受限、责任上限 1 万美元、且需由使用者承担对 VoxNexus 的赔偿。

**MT / TTS 对我们没有用**：MT 0.6B 引擎**没有 macOS 构建**（只有 Linux x64 和 Android arm64），且约 500 MiB 内存；TTS 只有闭源按音色包授权。我们润色继续用本地 Qwen3-0.6B 就行。

---

## 5. 替换可行性判定

### 5.1 VoxRT → **不可替换**（硬阻塞，且不是技术问题）

| 阻塞项 | 事实 |
|---|---|
| 没有 macOS 构建 | `VoxrtAsrNative.xcframework` v0.1.2 解包后只有 `ios-arm64` 和模拟器切片；`Package.swift` 只声明 `.iOS(.v16)`；README 的 macOS 一行是"Coming soon"；官网设备矩阵把 macOS 列为"Coming v2" |
| 无法自行编译 | Rust 运行时源码未公开 |
| 无 GPU | 二进制里查不到任何 Metal/CoreML/MPSGraph/ANE 符号；设计上是"no GPU, no NPU" |
| 语言不覆盖 | v1 仅英文；多语言路线图是 ES/FR/DE/IT/PT，**中文连名字都没出现**；加语言是付费合作 |
| 其它 | 约 150 MB 稳态堆 + 61 MB 模型；官网标称"~5 MB xcframework"实测约 20 MB；API 返回的是**追加式增量**而非可修正的部分结果，需要自己累积 |

即便它在 macOS 上有二进制，中文也是非起点——除非业务重心变成纯英文听写。

### 5.2 VoxNexus 开源权重 → **技术上可行，但不建议替换**

可行：macOS 有预编译 SDK，Apache-2.0 引擎，26–28 MB 模型，RTF 0.0323。

不建议的理由，按权重排序：

1. **中文准确率没有净收益。** 流式 12.76% vs 我们 11.54%（差 1.2 pt）；只有切到离线模式才勉强赢 0.19 pt。而我们的 App 本来就是按段离线识别（VAD 分段），等于用"离线持平 + 多 1 秒首词延迟"换"流式"这个我们并不需要的特性。
2. **丢日韩。** 开源权重只有 zh/en；SenseVoice 有 zh/en/**ja**/**ko**。README 明确写了"中英日韩"。
3. **丢 Metal 加速。** MNN 的 Metal 后端是关的，对 macOS 桌面端是纯负收益。
4. **首词延迟多约 1 秒。** 论文里 INT8 ONNX 在 iPhone 16 Pro 上 1.16 s 才出第一个词；官网 HUD 那个 30 ms 是"模型已打开后的首个假设"，不是首词延迟。
5. **接入成本高。** 新运行时 + 约 933 行 Swift 桥接 + 通用 xcframework 要自己用 `libtool`/`lipo`/`xcodebuild -create-xcframework` 拼 + HF 门控权重下载（App Store 沙箱里还得做许可确认 UX）。
6. **许可义务。** 非 OSI 许可，要署名 "Powered by VoxNexus"、随附许可与 NOTICE、衍生模型名必须含 "VoxNexus"。
7. **证据是自证的。** 头条数字来自自家 Open VN 基准和自家打分协议（同一组 7 个测试集，模型卡写 7.98%/8.94%，论文写 8.03%/9.00%）；仓库成熟度也薄（引擎 14 star，最后一次 push 2026-12-04，外部 PR 未合）。

### 5.3 VoxNexus 闭源 36 语言 SDK → **不适用**

按设备授权、无公开价格、需 NDA、每个 App 每个平台一份许可、设备席位制、首激活需联网；macOS 还要用 bundle ID 注册拿 App Key。试用仅 5 设备 / 5 语言 / 14 天。对我们这种自用 + App Store 分发的产品，代价与收益不匹配。

---

## 6. 建议

1. **保持 SenseVoice 为默认引擎**，不引入 VoxRT，不引入 VoxNexus。
2. **把 Qwen3-ASR-0.6B 做成 macOS 端"可选高精度引擎"**（不是替换）：CER 11.65% → 4.61%，英文专名保留 10/17 → 14/17，正好打在我们的痛点上。代价是内存 +1.3 GB、RTF 慢 5–10 倍（6.3 s 片段 102 ms → 1361 ms），所以做成手动开关/长句自动升级这类策略，而不是无条件默认。iOS 端内存吃紧，不建议上。
3. **短期更划算的优化**：针对 SenseVoice 的英文专名失败模式做热词/上下文偏置（项目里已有 `HotwordDictionary`），把 GitHub / PR / Xcode / TestFlight 这类词钉住，比换引擎划算得多。
4. **如果一定要引入流式**：注意 VoxRT/VoxNexus 的流式 API 返回的是追加增量而非可修正部分结果，我们的 `StableStreamingPrefix` 逻辑需要重写，收益只是首字延迟，不是准确率。
5. **保留这次调研的证据链**：下面的两份事实清单每条都带一手来源链接，需要复核时直接查。

---

## 附录 A：调研方法与可复现命令

```bash
# App 内稳态基准（Metal / CPU+AMX × SenseVoice / Qwen3-ASR）
cd 1agents/apps/voice_input_mac
RUN_QWEN3_ASR_BENCH=1 swift test --disable-sandbox --filter Qwen3ASRBenchmarkTests
# 测试片段需放在 /tmp/asr_bench/{01_real_fixture,02_short_zh,03_mid_bilingual_tech,
# 04_mid_terms_names,05_long_15s,06_accent_tw}.wav（16 kHz 单声道）

# 单条转写（注意：CLI 每进程有约 12 s Metal 编译固定开销，不可用于测延迟）
1transcribe /tmp/asr_bench/02_short_zh.wav -f txt
```

调研资料：
- 官方一手来源与技术报告：<https://arxiv.org/abs/2612.14803>（VoxNexus ASR 技术报告）、<https://github.com/VoxNexusAI/VoxNexus-sherpa-mnn>、<https://github.com/VoxNexusAI/VoxNexus-ASR-Demo>、<https://huggingface.co/voxnexusai/VoxNexus-ASR-zh-28M-v1>、<https://www.voxnexus.ai/blog/on-device-open-weight-models>、<https://www.voxnexus.ai/pricing>、<https://huggingface.co/voxnexusai/VoxNexus-ASR-zh-28M-v1/blob/main/LICENSE>
- VoxRT 侧：<https://voxrt.com/on-device-asr>、<https://voxrt.com/asr-comparison>、<https://github.com/VoxRT>、<https://github.com/VoxRT/voxrt-asr-ios>、<https://github.com/VoxRT/voxrt-asr-models>、<https://github.com/VoxRT/voxrt-asr-ios/blob/main/LICENSE-BINARY>
- 逐条事实清单（含每条来源链接）：[research/voxrt-fact-sheet.md](research/voxrt-fact-sheet.md)、[research/voxnexus-fact-sheet.md](research/voxnexus-fact-sheet.md)
