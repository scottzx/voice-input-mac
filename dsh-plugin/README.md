# @1agents/dsh-plugin-voice-input-mac

Apple Silicon Mac 专用的 DSH 语音输入插件，用于替换 DSH 对话输入框里原生的 CPU 语音输入按钮，改为直连本机常驻的 `VoiceInputMac.app`（Metal SenseVoice + VAD 自动分段 + 实时流式上屏 + 热词词典 + 可选本地/云端 LLM 润色）。

## 特性

- **自动替换原生按钮**：通过 `cordis.patch.yml` 关闭原生 `ui-voice-input` 与 `speech-to-text-sensevoice`，无缝接管输入框的 `conversation.input.activity` 插槽。客户端以 `priority: -1` 注册该 single 槽位（数值越小越先渲染），即使原生插件被重新启用也只会遮蔽它、不会再抛 `already has a registration at priority 0`。
- **Web 麦克风 + Mac 本地 Metal 引擎**：优先使用当前浏览器/移动端设备的 WebAudio 麦克风采集 16kHz PCM 流并实时推给 Mac 上的 `VoiceInputMac.app` 识别（同时保留 Mac 本机麦克风兜底）；若 App 未启动，点击按钮会自动静默拉起。
- **持续听写 + 实时上屏**：边说边按 VAD 分段实时写入当前 DSH 草稿，并在句末自动原地替换为润色后的结果；不占用剪贴板，不依赖辅助功能 `⌘V`。
- **发送后不自动停止**：点击发送只会锁住输入框（那一小段时间内编辑器拒写，识别到的文字先缓冲），**听写会话继续运行**，解锁后缓冲文字自动落进新草稿；想结束听写请点停止按钮（或按 `Esc`）。
- **安全回环通信**：仅监听 `127.0.0.1` 随机端口，凭据存于 `0600` 权限的 `~/Library/Application Support/VoiceInputMac/bridge.json`。

## 前提

- Apple Silicon Mac（`darwin/arm64`）
- Node.js 20+
- 已安装包含本机桥接能力的 `VoiceInputMac.app`（位于 `~/Applications/VoiceInputMac.app` 或 `/Applications/VoiceInputMac.app`）

## 构建与测试

```bash
npm install
npm run build
npm test
```

## 安装到 DSH

### 本地源码安装（推荐开发/自用）

```bash
dsh plugin --profile desktop add /absolute/path/to/dsh-plugin
```

安装后完全重启 DeepSeek Harness 即可生效。

### 发布到 npm（确认体验满意后）

```bash
npm publish --access public
```

发布后其他 Apple Silicon Mac 可直接安装：

```bash
dsh plugin --profile desktop add @1agents/dsh-plugin-voice-input-mac
```
