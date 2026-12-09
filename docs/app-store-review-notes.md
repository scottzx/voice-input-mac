# App Store Review Notes（可直接复制到 App Store Connect）

## 1. 隐私政策与支持网址（GitHub Pages）
- **Privacy Policy URL**: `https://scottzx.github.io/voice-input-mac/privacy.html`
- **Support URL**: `https://scottzx.github.io/voice-input-mac/`
- **App Privacy（隐私营养标签）**: 选择 **No, we do not collect data from this app（不收集任何数据）**

## 2. 审核备注（中英双语，直接粘贴到 App Store Connect › App Review Information › Notes）

```text
Thank you for reviewing Voice Input. All speech recognition (SenseVoice) and optional text polishing (Qwen3) run 100% offline on-device; no audio or typed text is ever uploaded.

1. Why Background Audio Mode (UIBackgroundModes = audio) is required (Guideline 2.5.4):
   - Voice Input provides a system custom keyboard for continuous offline voice dictation across other apps (e.g., Notes, Messages).
   - Because iOS keyboard extensions cannot directly capture microphone audio, the host app maintains an explicit user-started audio session while the user dictates in external apps.
   - Active microphone capture is always visibly indicated by iOS's orange mic indicator and our Live Activity on the Dynamic Island / Lock Screen, and automatically shuts off after user-configurable silence (default 5 minutes).

2. Why Keyboard Full Access (RequestsOpenAccess = true) is requested (Guideline 4.4.1):
   - Full Access is used strictly to exchange local on-device transcription results and session status between the keyboard extension and host app via a shared local App Group container (`group.work.1agents.VoiceInput`).
   - The keyboard extension makes zero network requests. When Full Access is disabled, offline text typing remains fully usable.

3. Quick Test Steps for Reviewer:
   1) Launch Voice Input -> open the "设置" (Settings) tab -> tap "从魔搭极速下载 SenseVoice（241 MB）" to download the offline speech model (no login required).
   2) Enable the keyboard in iOS Settings -> General -> Keyboard -> Keyboards -> Add New Keyboard -> Voice Input -> toggle "Allow Full Access".
   3) Return to Voice Input -> "语音" tab -> tap "开启后台语音会话" (or tap "开始试麦" to test directly in-app).
   4) Switch to Apple Notes, switch to the Voice Input keyboard, tap the mic bar and speak: recognized text streams directly into Notes while Live Activity displays real-time status.
```
