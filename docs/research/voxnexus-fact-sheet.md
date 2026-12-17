# VoxNexus — FACT SHEET (verified 2026-12-14)

Every bullet is sourced. `🚩` = not verifiable from public sources.

---

## 1. Accuracy of the open-weight models

**Test sets / benchmark**

- VoxNexus publishes **no AISHELL-1-only, WenetSpeech-only, or LibriSpeech-only CER/WER** for its models. Its headline numbers are on **Open VN**, its own benchmark (47 components, 116 eval units, ≈1,246 h; zh = 20 components ≈380.0 h / 286,255 utterances; en = 27 components ≈865.6 h / 249,086 utterances) — https://arxiv.org/abs/2612.14803, https://github.com/VoxNexusAI/voxnexus-asr-bench
- Open VN **includes** AISHELL-1, THCHS-30, FLEURS (zh read); WenetSpeech TEST_NET/TEST_MEETING, MagicData-RAMC, AliMeeting, AISHELL-4, AISHELL-5 (conversation); Mandarin Heavy Accent corpus; SpeechIO + GigaSpeechBench domains; CS-Dialogue, TALCS, ASCEND (code-switch); ChildTalk, ChildMandarin, SeniorTalk. English includes LibriSpeech test-clean/test-other + FLEURS; Rev16, AppTek, EdAcc, AMI, CHiME-6, MMCSG; AfriSpeech-Dialog, Svarah, ICNALE, CORAAL; Earnings-21, NPTEL2020; plus the 7 Open ASR Leaderboard sets — https://arxiv.org/html/2612.14803v1 (Sec. 4, Table 2/3)
- AISHELL-1 **is** used separately, but only as a **latency corpus** (100 test utterances, 496.38 s), not as an accuracy score — https://github.com/VoxNexusAI/VoxNexus-sherpa-mnn#2-measured-performance--accuracy

**Claimed numbers (exact)**

- zh streaming (0.96 s chunk): **12.76 % macro CER**; zh offline (full utterance): **11.35 % macro CER** — https://huggingface.co/voxnexusai/VoxNexus-ASR-zh-28M-v1, https://arxiv.org/abs/2612.14803
- en streaming (0.96 s chunk): **13.09 % macro WER**; en offline: **11.81 % macro WER** — https://huggingface.co/voxnexusai/VoxNexus-ASR-en-24M-v1
- Open ASR Leaderboard (7 public English sets, ≈154.6 h, 69,884 scored utt): **8.03 % WER offline / 9.00 % WER streaming** — https://arxiv.org/abs/2612.14803
- Blog frames it as "8.03 % WER" on the 7 Open ASR sets vs Whisper large-v3-turbo (809 M) at **8.39 %** — https://www.voxnexus.ai/blog/on-device-open-weight-models
- 🚩 **Numeric inconsistency**: the model cards / demo READMEs say **7.98 % offline / 8.94 % streaming** on the same 7 Open ASR sets, not 8.03 / 9.00. The paper explains a protocol difference (Earnings-22 decoded as full calls + its own pinned Sept-2025 normalizer) but the two figures are both presented as "the same 7 sets" — https://github.com/VoxNexusAI/VoxNexus-sherpa-mnn (table in §2.3), https://github.com/VoxNexusAI/VoxNexus-ASR-Demo/blob/main/android/README.md

**Comparison table vs SenseVoice / Whisper / Paraformer (zh, Open VN offline)**

| Model | Params | Macro CER |
|---|---:|---:|
| Paraformer-large | 220 M (est.) | 11.16 % |
| **VoxNexus-ASR-zh-28M-v1** | **28 M** | **11.35 %** |
| SenseVoiceSmall | 234 M (est.) | 11.54 % |
| Whisper large-v3-turbo | 809 M | 30.91 % |
| Whisper small / base / tiny | 244 M / 74 M / 39 M | 34.49 / 60.71 / 95.56 % |

— https://huggingface.co/voxnexusai/VoxNexus-ASR-zh-28M-v1 (Open VN offline table)

**Comparison table (en, Open VN offline)**

| Model | Params | Macro WER |
|---|---:|---:|
| Canary-1B-v2 | 980 M | 12.55 % |
| **VoxNexus-ASR-en-24M-v1** | **24 M** | **11.81 %** |
| Whisper large-v3-turbo | 809 M | 13.57 % |
| SenseVoiceSmall | 234 M (est.) | 14.19 % |

— https://huggingface.co/voxnexusai/VoxNexus-ASR-en-24M-v1

**Streaming vs offline gap**

- "Switching the same weights from offline to 0.96 s streaming costs roughly **1–1.4 points**" (zh 11.35 → 12.76 = +1.41; en 11.81 → 13.09 = +1.28) — https://arxiv.org/html/2612.14803v1 (Conclusion)
- Chunk sweep (zh CER / en WER, Open VN subset; default left context 3.84 s): 0.32 s → 13.89 / 13.96 · 0.48 s → 13.38 / 13.57 · 0.64 s → 13.10 / 13.30 · **0.96 s → 12.71 / 13.01** · 1.28 s → 12.43 / 12.80 · offline → 11.35 / 11.74. "Each halving of the chunk costs 0.67–0.79 points (zh) and 0.50–0.66 (en)". Extending left context 3.84 s → 10.24 s gains **at most 0.24 points** — https://arxiv.org/html/2612.14803v1 (Table 10)
- Quantization cost: dynamic INT8 costs only **+0.12 pp** zh CER, **+0.17 pp** en WER vs FP32 — https://arxiv.org/html/2612.14803v1 (Table 11)
- Scene-level zh streaming: conversation 17.01 %, accents 10.73 %, code-switching 9.75 %, child/senior 15.20 % — https://arxiv.org/abs/2612.14803

---

## 2. Architecture

- **RNN-T (Transducer).** "Streaming Zipformer + **stateless predictor + RNN-T joiner**"; conv front end + **six Zipformer encoder stacks at different frame rates**. **Not** Paraformer, **not** Conformer — https://arxiv.org/html/2612.14803v1 (Table 1, §3 "Architecture")
- Encoder lineage = original Zipformer, "size changed only" (https://arxiv.org/abs/2310.11230) — https://arxiv.org/html/2612.14803v1
- Training: **pruned RNN-T loss + auxiliary CTC**, dynamic chunk & context masking so one weight set serves streaming + offline; weight averaging — same source
- **Streaming chunk = 0.96 s; left context = 3.84 s** (defaults). Sensitivity sweep published over 0.32–1.28 s chunks × 2.56/3.84/5.12/10.24 s left context — same source (Table 1, Table 10)
- 🚩 **Lookahead / right-context not stated numerically** anywhere public (it is baked into the exported graph). Practical proxies: ~1 s to first hypothesis on released exports, and the model **needs 1.5 s of trailing silence** appended at EOF to flush the last 1–2 words — https://huggingface.co/voxnexusai/VoxNexus-ASR-zh-28M-v1 (Quick Start "Streaming EOF Tip")
- **Vocabulary: zh = 3,000 tokens** (CJK-char), **en = 756 tokens** (BPE). Exact params: zh **28,886,387**, en **24,281,699** — https://huggingface.co/voxnexusai/VoxNexus-ASR-zh-28M-v1, https://huggingface.co/voxnexusai/VoxNexus-ASR-en-24M-v1 (Model Specifications)
- Audio: 16 kHz mono, 80-dim log-Mel; decoding `modified_beam_search`, `max_active_paths=4`, `blank_penalty` 0.6 (zh) / 0.0 (en) — same source
- **Punctuation: EN = yes** ("cased & punctuated"), verified from the shipped demo screenshot output `"Hello everyone. Let's review our product launch schedule for tomorrow"` — https://github.com/VoxNexusAI/VoxNexus-ASR-Demo/blob/main/docs/screenshots/macos_en_stream.png
- 🚩 **Punctuation: ZH = unverified.** The zh model card never claims punctuation, the arXiv paper never mentions punctuation (grep: zero hits for "punctuat"/"emotion"), and the demo's zh screenshot is a single clause (`导致城投债券发行产生较高的风险溢价`) so it proves nothing either way — https://huggingface.co/voxnexusai/VoxNexus-ASR-zh-28M-v1, https://github.com/VoxNexusAI/VoxNexus-ASR-Demo/blob/main/docs/screenshots/macos_zh_stream.png
- **Emotion: NO.** No emotion/event tags for VoxNexus models anywhere in the cards, the paper, or the repos. (The embedded `sherpa-mnn` codebase *does* expose SenseVoice `lang/emotion/event` fields and separate punctuation models — `SherpaMnnCreateOnlinePunctuation`, `SherpaMnnOfflineSenseVoiceModelConfig` — but VoxNexus ships no such model and does not use them) — https://github.com/VoxNexusAI/VoxNexus-sherpa-mnn/blob/main/sherpa-mnn/sherpa-mnn/c-api/c-api.h
- **SenseVoice-compat**: the sherpa-mnn C API *can* run SenseVoice (`SherpaMnnOfflineSenseVoiceModelConfig`), but VoxNexus ships **no** SenseVoice weights — https://github.com/VoxNexusAI/VoxNexus-sherpa-mnn/blob/main/sherpa-mnn/sherpa-mnn/c-api/c-api.h

---

## 3. Licensing of the weights (CRITICAL)

**Community License 1.0 (ASR) — https://huggingface.co/voxnexusai/VoxNexus-ASR-zh-28M-v1/blob/main/LICENSE**

- **§2.3 "No fee. No fee is payable for any use permitted under this Agreement."**
- **§2.1** worldwide, non-exclusive, non-transferable, **royalty-free**; covers use, reproduce, modify, create Derivative Models, distribute, and **provide as a hosted service**
- **§3.1 Registration**: before first Commercial Use, register via (a) https://voxnexus.ai/community-license/register or (b) the HF gated-repo access form selecting "Commercial". Either suffices. "Registration takes effect **immediately** upon submission, and VoxNexus will send a registration ID." **VoxNexus does not approve or reject Registrations.**
- **§3.4** No registration needed for Evaluation Use, non-commercial personal/academic/research use, or **End Users of an Integrated Product**
- **§3.3** Each Commercial Entity in a supply chain registers separately; integrators must name downstream customers
- **§4.1** Distribution: ship the Agreement + unmodified NOTICE + tell commercial recipients about registration
- **§4.2 Attribution**: must display **"Powered by VoxNexus"** on website / UI / docs / About / release materials. "**Display on the user interface of a device is not required.**"
- **§4.3 Derivative Models**: keep this license; name must **contain but not begin with** "VoxNexus" (e.g. `acme-meeting-VoxNexus-ASR-zh`); add a NOTICE line describing the change; no implying VoxNexus endorsement
- **§5** Outputs are yours; training other models on transcripts is unrestricted; a model trained solely on Outputs is **not** a Derivative Model
- **§6 Acceptable Use**: no unlawful use; no intercepting/recording/transcribing speech without legally required notice/consent; no covert surveillance; **you are responsible for consents/notices, "including for always-on or continuous listening features"**
- **§10** VoxNexus total liability capped at **USD 100**; **§11** you indemnify VoxNexus; **§9** "AS IS", no non-infringement warranty
- **§14.1** Singapore law, SIAC arbitration
- 🚩 **No MAU cap, no per-device fee, no revenue cap, no volume cap anywhere in the ASR license.** It is a genuine free-commercial-after-registration license.

**Registration form — https://www.voxnexus.ai/community-license/register**

- Requires: Name, **work email**, phone (optional), company legal name, country, type of use (product/service · internal business · solution provider), use case, and the license checkbox. "your registration takes effect on submission"
- **ASR = "free commercial use after registration"** (no revenue threshold). **MT = "free commercial use after registration for organizations with annual revenue (including affiliates) of USD 1M or less"**; above that → Enterprise License, notify within 30 days, 90-day grace period — https://www.voxnexus.ai/community-license/register

**Community License 1.0 (MT) — https://huggingface.co/voxnexusai/VoxNexus-MT-0.6B/blob/main/LICENSE**

- **Revenue Threshold = USD 1,000,000** annual revenue incl. affiliates (§1.10). Above it, Commercial Use needs a separate Enterprise License (§2.3, §3.3)
- Also bound by **Gemma Terms of Use** (§6) — MT is derived from T5Gemma 2; Gemma Prohibited Use Policy applies and prevails (§6.5)
- Same "Powered by VoxNexus" attribution, same derivative-naming rule, same Outputs ownership

**Proprietary 36-language SDK — paid, per-device**

- https://www.voxnexus.ai/pricing: "On-device SDK is licensed **per device**"; "contact us at partner@voxnexus.ai. Tell us your target devices, platforms and expected volume, and we'll prepare a quote." **No public price.**
- https://www.voxnexus.ai/models/evaluation (04 Activation & licensing):
  - Register an application (platform + app identifier: **bundle ID for iOS/macOS**), optional cert-SHA-256 pinning, **max 10 App Keys per app**
  - "A license is bound to applications — at most one application per platform per license"
  - **First activation requires a network connection once**, then runs offline
  - **"Each activated device uses one seat of the license's device quota."** License can be perpetual, fixed-term, or valid N days after each device activates
  - **Free trial: 5 devices, 5 languages, 14 days**, each capability once
  - Commercial: "per-device, annual and minimum-volume commitments" → quote required
  - Evaluation flow: Apply → review (1–2 h) → **mutual NDA** → license issued + SDK built → activate. Company registration document required (PDF/JPG/PNG ≤10 MB)
- https://www.voxnexus.ai/models (02 Integration): create app → **complete NDA** → download custom SDK → activate with App Key; "Each device activates against your license upon first connection."

**Engine & dependency licenses — all permissive, no conflict**

| Component | License | URL |
|---|---|---|
| `VoxNexus-sherpa-mnn` | **Apache-2.0** | https://github.com/VoxNexusAI/VoxNexus-sherpa-mnn/blob/main/LICENSE |
| `VoxNexus-ASR-Demo` (all 6 platform clients) | **Apache-2.0** | https://github.com/VoxNexusAI/VoxNexus-ASR-Demo/blob/main/LICENSE |
| `alibaba/MNN` 3.6.2 | **Apache-2.0** | https://github.com/VoxNexusAI/VoxNexus-sherpa-mnn/blob/main/licenses/mnn-sherpa-third-party.txt |
| `k2-fsa/sherpa-onnx` & `sherpa-mnn` v1.10.46 | Apache-2.0 | same file |
| `kaldi-native-fbank` 1.21.1, `kaldi-decoder` 0.2.6, `kaldifst` 1.7.11, OpenFst, `simple-sentencepiece` 0.7 | Apache-2.0 | same file |
| `Eigen` 3.4.0 | MPL-2.0 **/ Apache-2.0** (dual) | same file |
| `silero-vad` (optional VAD model, 2.31 MB) | **MIT** | same file |
| `voxnexus-mt.cpp` | **MIT** | https://github.com/VoxNexusAI/voxnexus-mt.cpp |
| **VoxNexus ASR weights** | **Community 1.0** (not OSS) | https://huggingface.co/voxnexusai/VoxNexus-ASR-zh-28M-v1/blob/main/LICENSE |

- MNN's Apache-2.0 is fine for an App Store app; combined with the engine's Apache-2.0 and MIT Silero VAD, **no copyleft anywhere**.

---

## 4. macOS engineering reality

**C API** — `sherpa-mnn/c-api/c-api.h`, shipped verbatim (100 % drop-in ABI with upstream sherpa-mnn) — https://github.com/VoxNexusAI/VoxNexus-sherpa-mnn/blob/main/sherpa-mnn/sherpa-mnn/c-api/c-api.h

- Streaming: `SherpaMnnCreateOnlineRecognizer` · `SherpaMnnCreateOnlineStream` · `SherpaMnnOnlineStreamAcceptWaveform` · `SherpaMnnIsOnlineStreamReady` · `SherpaMnnDecodeOnlineStream` · `SherpaMnnOnlineStreamInputFinished` · `SherpaMnnOnlineStreamIsEndpoint` · `SherpaMnnOnlineStreamReset` · `SherpaMnnGetOnlineStreamResult` · `SherpaMnnDestroyOnlineRecognizer/Stream/RecognizerResult`
- Offline: `SherpaMnnCreateOfflineRecognizer` · `SherpaMnnCreateOfflineStream` · `SherpaMnnAcceptWaveformOffline` · `SherpaMnnDecodeOfflineStream` · `SherpaMnnGetOfflineStreamResult` (+ `…AsJson`)
- **VAD (bundled Silero VAD .mnn)**: `SherpaMnnCreateVoiceActivityDetector` · `SherpaMnnVoiceActivityDetectorAcceptWaveform` · `…Detected` · `…Empty` · `…Front` · `…Pop` · `…Flush` · `…Reset` · `SherpaMnnDestroySpeechSegment` · `SherpaMnnDestroyVoiceActivityDetector`
- Config struct `SherpaMnnOnlineRecognizerConfig`: `feat_config{sample_rate=16000, feature_dim=80}` · `model_config{transducer{encoder,decoder,joiner}, tokens, num_threads, provider="cpu", model_type="zipformer2", modeling_unit}` · `decoding_method` · `max_active_paths` · `enable_endpoint` + `rule1/2/3_min_trailing_silence`/`rule3_min_utterance_length` · `hotwords_file`/`hotwords_score` · `blank_penalty` — same source
- Offline config also supports `transducer`, `paraformer`, `nemo_enc_dec_ctc`, `whisper`, `fire_red_asr`, `moonshine`, `tdnn`, `sense_voice` model types — same source
- TTS is in the header (`SherpaMnnCreateOfflineTts`, VITS + Matcha configs) but the macOS build disables it (`-DSHERPA_MNN_ENABLE_TTS=OFF`) and **no TTS weights are released** — https://github.com/VoxNexusAI/VoxNexus-sherpa-mnn/blob/main/scripts/build-macos-arm64.sh

**Prebuilt macOS binaries — YES**

- Release **v0.1.1** (2026-12-04): `VoxNexus-sherpa-mnn-v0.1.1-macos-arm64.tar.gz` **6.39 MiB** (`bin/voxnexus-sherpa-mnn-cli` + `libMNN.dylib` + `libsherpa-mnn-c-api.dylib` + `.a` + `include/`), target **macOS 11.0+**; `…-macos-x64.tar.gz` 7.47 MiB (Intel, AVX2) — https://github.com/VoxNexusAI/VoxNexus-sherpa-mnn/releases/tag/v0.1.1
- v0.1.0 (2026-11-28) also present — https://github.com/VoxNexusAI/VoxNexus-sherpa-mnn/releases/tag/v0.1.0
- **No macOS `.xcframework` is published for the engine** (only `ios-xcframework`). The demo **builds one locally**: `macos/scripts/fetch-prebuilt-sdk.sh` downloads arm64 + x64 tarballs, verifies SHA-256, `xcrun libtool -static` merges the `.a`s, `xcrun lipo` makes a universal `macos-arm64_x86_64/libVoxNexusSherpaMnn.a`, writes `Headers/module.modulemap`, then `xcodebuild -create-xcframework` → `macos/third_party/VoxNexusSherpaMnn.xcframework` — https://github.com/VoxNexusAI/VoxNexus-ASR-Demo/blob/main/macos/scripts/fetch-prebuilt-sdk.sh
- ⚠️ **Version skew**: the script defaults to **v0.1.0** (`VOXNEXUS_SHERPA_MNN_VERSION:-v0.1.0`) while the latest engine release is **v0.1.1**. Override the env var to get v0.1.1. The macOS app itself reports `v0.1.0` in its UI — https://github.com/VoxNexusAI/VoxNexus-ASR-Demo/blob/main/macos/README.md

**CPU-only — NO Metal / CoreML / GPU**

- macOS build flags: `-DMNN_METAL=OFF -DMNN_METAL_TENSOR=OFF -DMNN_COREML=OFF -DMNN_OPENCL=OFF`, with `-DMNN_ARM82=ON -DMNN_SME2=OFF -DMNN_LOW_MEMORY=ON`, `CMAKE_OSX_DEPLOYMENT_TARGET=11.0` — https://github.com/VoxNexusAI/VoxNexus-sherpa-mnn/blob/main/scripts/build-macos-arm64.sh
- Swift bridge hardcodes `provider = "cpu"` — https://github.com/VoxNexusAI/VoxNexus-ASR-Demo/blob/main/macos/VoxNexusOpenASR/Engine/SherpaMnnBridge.swift
- Proprietary SDK also has **no** Apple GPU path: hardware acceleration exists only on MediaTek MT6881/MT6899 APU for dedicated EN/FR/ZH models; "All other models run on the CPU" — https://www.voxnexus.ai/models/evaluation
- ⇒ **This is a direct regression vs your current transcribe.cpp + Metal setup.**

**Build from source**

- `./scripts/build-macos-arm64.sh` (or `build-macos-x64.sh`) → stages `build/macos-arm64/sdk/`; builds MNN 3.6.2 static **and** shared, then sherpa-mnn (C API on, TTS/JNI/diarization/PortAudio/WebSocket off), then CLI + examples. Deps: `third_party/MNN` (Apache-2.0) + `sherpa-mnn` v1.10.46 — https://github.com/VoxNexusAI/VoxNexus-sherpa-mnn/blob/main/scripts/build-macos-arm64.sh
- Compile CLI/examples against an existing SDK: `cmake -S . -B build-cli -DVOXNEXUS_SDK_DIR=/path/to/sdk -DVOXNEXUS_LINK_STATIC=OFF` — https://github.com/VoxNexusAI/VoxNexus-sherpa-mnn#52-building-from-source-across-platforms
- Model fetch: `./scripts/download-hf-model.sh zh|en --token "$HF_TOKEN" --out-dir ./models/zh [--variant offline] [--with-vad]` — same repo

**Model import flow (macOS app)**

- 4 channels in the Model Manager: (1) single `.zip` bundle, (2) `HF_TOKEN` direct download, (3) unzipped folder / loose files (`encoder.mnn`, `decoder.mnn`, `joiner.mnn`, `tokens.txt`), (4) Finder drop into `~/Documents/VoxNexusOpenASR/models/{zh,en}` → **Zero bundled ASR weights** in repo or any release artifact — https://github.com/VoxNexusAI/VoxNexus-ASR-Demo/blob/main/macos/README.md
- Weights land in `~/Library/Application Support/VoxNexusOpenASR/models/{zh,en}/` with companion LICENSE + NOTICE; ZIP extraction is a hand-rolled Zip-Slip-safe `<zlib.h>` C extractor (`vn_extract_zip_archive`) — same source + https://github.com/VoxNexusAI/VoxNexus-ASR-Demo/blob/main/macos/VoxNexusOpenASR/Native/AppleSysHelpers.c

**Swift wrapper — YES**

- `macos/VoxNexusOpenASR/Engine/SherpaMnnBridge.swift` (933 lines): an `actor` wrapping the C API (`import VoxNexusSherpaMnn` from the generated modulemap), incl. Silero VAD actor, Mach `phys_footprint`/thread-CPU telemetry, endpoint detection, tail-padding flush — https://github.com/VoxNexusAI/VoxNexus-ASR-Demo/blob/main/macos/VoxNexusOpenASR/Engine/SherpaMnnBridge.swift
- Audio: `AudioCaptureService.swift` uses CoreAudio `AVAudioEngine`, resamples 48/44.1 kHz → 16 kHz mono, emits 960-sample (60 ms) Float32 frames — same directory

**Measured on Apple Silicon (in-app, 2T, VAD on, 4.00 s samples)** — https://github.com/VoxNexusAI/VoxNexus-ASR-Demo/blob/main/macos/README.md

| Case | Cold load | TTFT | RTF | phys_footprint |
|---|---|---|---|---|
| zh-stream 60 ms | 255.4 ms (46.4 ms warm) | 68.8 ms (32.2 ms warm) | 0.0516 (0.0323 warm) | 107.1–129.5 MB |
| zh-offline (VAD + 1-shot) | — | — | 0.0231 | 115.4 MB |
| en-stream 60 ms | 142.2 ms | 29.5 ms | 0.0259 | 99.9–124.5 MB |
| en-offline | — | — | 0.0256 | 129.3 MB |
| CLI engine, AISHELL-100 | 36.5 ms | — | 0.0108 stream / 0.0109 offline | 76.4 MiB |

- ⚠️ Your premise's "cold load 46–69 ms" is the **warm** number for zh (46.4 ms) — true cold load is 142–255 ms. The CLI (no UI shell) is 36.5 ms.

**Known issues / gotchas**

- App deployment target **macOS 13.0+**, universal arm64+x86_64; Xcode 15+; SDK itself is macOS 11.0+ — https://github.com/VoxNexusAI/VoxNexus-ASR-Demo/blob/main/macos/README.md
- **glibc is a non-issue on macOS** (the glibc 2.35+ requirement is Linux-only); dylibs use `@rpath`/`@loader_path` and are `install_name_tool`-patched + ad-hoc `codesign`ed — https://github.com/VoxNexusAI/VoxNexus-sherpa-mnn/blob/main/scripts/build-macos-arm64.sh
- Two distribution tracks exist: **Track A** Developer-ID-signed + `notarytool`-notarized universal DMG (`app-sandbox=false`, `audio-input=true`, `network.client=true`); **Track B** Mac App Store / TestFlight sandbox entitlements (`app-sandbox=true`, `files.user-selected.read-only=true`) + `PrivacyInfo.xcprivacy` — same macOS README
- **App Store risk**: no ASR weights may be bundled ("Zero Bundled ASR Model Weights"), so an App Store build must download weights post-install; and per https://www.voxnexus.ai/models/evaluation, "On iOS, runtime components ship with your app and cannot be downloaded later" — i.e. the pattern is expected to work, but weight delivery + licence acceptance UX + HF-gated download from inside a sandboxed Mac App Store app (network + HF login) all need solving.
- Static-linking the universal `.a` (as the demo does) sidesteps dylib-signing/rpath problems entirely — recommended for MAS.

---

## 5. The four open-weight models

Per the blog and the HF org listing (only **4** models exist — https://huggingface.co/api/models?author=voxnexusai):

| # | Model | Params | Published size | Format | HF |
|---|---|---:|---|---|---|
| 1 | `VoxNexus-ASR-en-24M-v1` | 24 M (24,281,699) | **24.50 MiB** `.zip` / 26.6 MiB `.mnn`; offline bundle 29.55 MiB; FP32 ONNX 90.8 MiB; INT8 ONNX 26.02 MiB | MNN W8 + ONNX FP32/INT8 | https://huggingface.co/voxnexusai/VoxNexus-ASR-en-24M-v1 |
| 2 | `VoxNexus-ASR-zh-28M-v1` | 28 M (28,886,387) | **29.51 MiB** `.zip` / 32.5 MiB `.mnn`; offline bundle 35.08 MiB; FP32 ONNX 99.6 MiB; INT8 ONNX 28.25 MiB | MNN W8 + ONNX FP32/INT8 | https://huggingface.co/voxnexusai/VoxNexus-ASR-zh-28M-v1 |
| 3 | `VoxNexus-MT-0.6B` | **631 M** | **1,203.32 MiB** `model.safetensors` (BF16) | Safetensors / Transformers | https://huggingface.co/voxnexusai/VoxNexus-MT-0.6B |
| 4 | `VoxNexus-MT-0.6B-GGUF` | 631 M | **346.04 MiB** `VoxNexus-MT-0.6B-Q4_0.gguf` | GGUF Q4_0 (QAT) | https://huggingface.co/voxnexusai/VoxNexus-MT-0.6B-GGUF |

- Blog lists exactly these four: "Models 1 and 2 are for speech recognition, in English (24M parameters) and Chinese (28M parameters). Models 3 and 4 are for machine translation, both with 0.6B parameters but in different builds." — https://www.voxnexus.ai/blog/on-device-open-weight-models
- **There is no open-weight TTS.** TTS (47 languages, 85 voice packs) exists only inside the proprietary SDK — https://www.voxnexus.ai/models/evaluation
- A 5th artifact, **VoxNexus-MT-0.6B SPT1** (1.016-bit MLP, 160 MiB), exists but is **not released** — license+SDK application required — https://huggingface.co/voxnexusai/VoxNexus-MT-0.6B

---

## 6. MT & TTS — do they matter for a dictation app?

- **MT (open weights)**: T5Gemma-2-derived, 12 enc + 6 dec layers, shared vocab 128,219, **33 languages & script variants**, 1,056 directions, any-to-any (no English pivot) — https://huggingface.co/voxnexusai/VoxNexus-MT-0.6B, https://www.voxnexus.ai/blog/on-device-open-weight-models
- Quality claim: beats evaluated open models up to 2 B on FLORES + WMT24++ (COMETKiwi-XXL); SPT1 scores **74.40 FLORES** vs Hy-MT2-1.8B FP **73.29** at 160 MiB vs 3.3 GiB; **+17.5 % relative BLEU vs Hy-MT2** for the proprietary mt-ultra (548 MiB) — https://www.voxnexus.ai/blog/on-device-open-weight-models, https://www.voxnexus.ai/models
- Speed: Q4_0 ≈ **97.8 tok/s** decode on 1 CPU thread (4 Android phones), first token 489 ms, mean peak PSS 515 MiB; SPT1 115.5 tok/s / 384 MiB — https://github.com/VoxNexusAI/voxnexus-mt.cpp, https://huggingface.co/voxnexusai/VoxNexus-MT-0.6B
- 🚩 **MT engine has NO macOS build**: "Platforms: **Linux x86-64 and Android arm64-v8a are tested**"; prebuilt packages exist only for `linux-x64` and `android-arm64-v8a`. There is an iOS app repo (`voxnexus-mt-ios`, MIT) and a browser Space, but **no macOS target** — https://github.com/VoxNexusAI/voxnexus-mt.cpp, https://github.com/VoxNexusAI (org repo list)
- **TTS (proprietary only)**: 47 languages, 85 voice packs, 16.6–331.6 MiB each; **Chinese (Mandarin) 5 packs, 29.4–254.5 MiB**; voice cloning for en/fr/de/nl/pt-BR/es; min chipset MediaTek MT6878; iPhone 16 Pro: 67/68 configs at RTF < 0.5, first audio < 500 ms, memory < 600 MiB — https://www.voxnexus.ai/models/evaluation
- **For a dictation app**: MT is only useful for *cross-language output*, not for polishing; MT's ~500 MiB memory + no macOS build makes it a poor fit for "polish the selected text". There is **no open-weight, no macOS, low-latency text-polishing/LLM model** in this release. A local LLM (e.g. MLX/Ollama) remains the practical tool for polishing.

---

## 7. The 2 GB Android claim & entry-level chips

- Blog claim: "The results of our benchmarks include speech recognition running faster than real time on a **2 GB Android phone**. That means even a **$70 phone** can run our speech recognition models." — https://www.voxnexus.ai/blog/on-device-open-weight-models
- Device = **TECNO POP 7**, 2 GB RAM, Android 12 Go, 32-bit armeabi-v7a, UNISOC SC9863A (28 nm A55), 4 threads — https://github.com/VoxNexusAI/VoxNexus-sherpa-mnn (table §2.1), https://arxiv.org/html/2612.14803v1 (§6)
- Measured **zh, open weights, 8-bit MNN on `VoxNexus-sherpa-mnn`**: stream RTF **0.3888** (upstream MNN+sherpa-mnn 0.6231), offline RTF 0.3856, cold load 720.6 ms, peak 85.8 MiB; 100/100 utterances completed — same sources
- **vs SenseVoiceSmall (234 M INT8 on sherpa-onnx) on the same POP 7: RTF 0.8611 and only 47/100 utterances completed**, 12.8 s init, 328.7–450.2 MiB peak — https://arxiv.org/html/2612.14803v1 (§6.2)
- en open weights on POP 7: **RTF 0.5063** — https://huggingface.co/voxnexusai/VoxNexus-ASR-en-24M-v1
- The **proprietary engine** on POP 7: 11.5 ms init, 55.2 MiB peak, P95 chunk 92.1 ms (9.6 % of the 960 ms budget) — https://arxiv.org/html/2612.14803v1 (Table 15)
- **MediaTek Helio G81**: measured on **Motorola Moto G05** (Helio G81 12 nm) — open-weight zh streaming RTF **0.1311** (2T), cold load 312.4 ms, peak 89.1 MiB — https://github.com/VoxNexusAI/VoxNexus-sherpa-mnn (§2.1). The proprietary SDK's published "minimum chipset for ASR = Helio G81 and above" cites **exactly** RTF 0.131 / 312 ms / 89.1 MiB — https://www.voxnexus.ai/models/evaluation. 🚩 *Observation, not a stated claim*: those numbers are numerically identical to the **open-weight sherpa-mnn** Moto G05 row, so the proprietary "minimum chipset" evidence appears to be the open-weight engine measurement.
- Proprietary chipset floors: ASR **Helio G81+**, MT **Helio G85+**, TTS **MT6878+**; S2ST = max of the three. MediaTek APU acceleration only on **MT6881 / MT6899** for dedicated EN/FR/ZH models; all other models CPU — https://www.voxnexus.ai/models/evaluation
- **So: the 2 GB claim is NOT proprietary-only.** The *open weights* demonstrably run faster than real time on a 2 GB 32-bit POP 7 — but only via `VoxNexus-sherpa-mnn`/MNN CPU; on stock `sherpa-onnx` the same INT8 ONNX export needs **23.2 s to initialize** on that device — https://arxiv.org/html/2612.14803v1 (Table 15)

---

## DEAL-BREAKERS for a macOS App Store dictation app

1. **Language coverage collapses.** Open weights = **zh + en only**. Your current SenseVoiceSmall covers **zh/en/ja/ko** (+ emotion/event). VoxNexus open weights have **no Japanese and no Korean** at all. The 36-language ASR is **proprietary and per-device licensed** — a 36-lang license is quoted per device with no public price. Japanese/Korean in the proprietary SDK are **234 M models, 240.5 MiB each** — https://www.voxnexus.ai/models/evaluation. **Losing ja/ko is, on its own, disqualifying** unless you keep SenseVoice for those or pay for the commercial SDK.
2. **No emotion/event tags.** SenseVoice emits emotion + event tags; VoxNexus emits plain transcripts. Zero mention in cards/paper/repos. (Mitigation: sherpa-mnn *can* run SenseVoice — but then you're back to SenseVoice.)
3. **CPU-only — no Metal.** `MNN_METAL=OFF`, `MNN_COREML=OFF`, `provider="cpu"` hardcoded. Your transcribe.cpp+Metal path is faster per watt; VoxNexus gives you ~0.03 RTF on CPU, which is fine, but you lose the GPU.
4. **Licensing is workable but non-OSS and has real obligations:** mandatory **"Powered by VoxNexus"** attribution (§4.2 — UI display on a *device* is not required, so a Mac app can put it in About/README instead); must ship the **Community License + unmodified NOTICE**; derivative models must keep the licence and be **named with "VoxNexus" inside the name** (§4.3); **≤ USD 100 liability cap + you indemnify VoxNexus**; Section 6 requires you to obtain user consent for recording/transcription (a dictation app must surface a mic-consent flow). No revenue/MAU/device cap — genuinely free for commercial use after a 2-minute registration.
5. **Weights are behind a gated HF repo.** Access requires an HF account + a form; commercial use requires *either* that form selecting "Commercial" *or* the website registration. Shipping to end users: you can redistribute (Integrated Product, §1.10) provided you include the licence + NOTICE. But **no weights are bundled in any binary**, so an App Store build must fetch them at runtime (and the user must accept the licence). Also: **the license terms are Community 1.0, not Apache-2.0/MIT** — an App Store "open source" story is weaker than SenseVoice's.
6. **First-word latency is ~1 s, not ~30 ms.** The 26–32 ms "TTFT" in the demo HUD is *time to first hypothesis within an already-open model*, not user-perceived latency. Real numbers: released 0.96 s INT8 ONNX on stock sherpa-onnx commits its first word in **1.16 s on iPhone 16 Pro**; the proprietary 0.32 s build commits in 0.81–0.84 s. A dictation UX that needs <500 ms feedback would need the 0.32 s chunk (costs +1.2–1.3 points accuracy) — https://arxiv.org/html/2612.14803v1.
7. **Streaming accuracy is 1.3–1.4 points worse than offline** (zh 12.76 vs 11.35; en 13.09 vs 11.81). On the zh Open VN subset, **VoxNexus streaming (12.76 %) is ~1.2 points *worse* than SenseVoiceSmall offline (11.54 %)**; VoxNexus only edges SenseVoice in **offline** mode (11.35 % vs 11.54 %), a 0.19-point margin from an 8× smaller model. So on the zh number that matters most, VoxNexus is **not a clear win** — you trade SenseVoice's ja/ko/emotion for ~0.2 points of zh CER offline, at the cost of Metal and ~1 s of first-word latency.
8. **MT/TTS are near-useless here.** MT is 346 MiB / ~500 MiB peak RAM with **no macOS build**; TTS is proprietary, per-device licensed, 16.6–331.6 MiB per voice pack. There is **no open polishing model** — keep your own local LLM for text polishing.
9. **Engineering tax.** New C/C++ runtime (MNN 3.6.2, Apache-2.0) + a 933-line Swift bridge to re-implement on your own app; the universal `.xcframework` is assembled by a script from static `.a`s, not shipped; the demo pins engine **v0.1.0** while **v0.1.1** is out; weights must be redistributed or downloaded from a **gated HF repo** inside a sandboxed App Store app (network + HF auth), which is a real UX and review risk.
10. **Evidence-quality caveats.** The headline accuracy comes from **VoxNexus's own benchmark (Open VN)**, not AISHELL-1/WenetSpeech/LibriSpeech headlines — though Open VN *contains* those sets, its scoring protocol is VoxNexus's own, and the paper explicitly reports a "test-set overlap audit" and concedes the Open ASR numbers differ (8.03 % vs 7.98 %) depending on protocol. All benchmark numbers are **self-reported**; no independent reproduction is published. Repo maturity is thin (14 stars on the engine, 107 on the demo; `VoxNexus-sherpa-mnn` last pushed 2026-12-04; upstream PRs are not merged — "External Pull Requests are not merged directly at this stage").

### Bottom line
**VoxNexus open weights are not a drop-in replacement for SenseVoiceSmall** in a zh/en/ja/ko macOS dictation app: they drop ja/ko and emotion entirely, are CPU-only, have ~1 s real first-word latency, and are ~1.2 points worse than SenseVoice on zh streaming CER despite a 0.96 s chunk. Their licensing *is* workable (free commercial after registration, Apache-2.0 engine/MNN, no revenue/MAU/device cap), and the *offline* zh number (11.35 %) is genuinely competitive. The realistic play: keep SenseVoiceSmall (or add VoxNexus offline as a second zh engine), and treat VoxNexus as an interesting CPU-only zh/en option rather than a replacement.
