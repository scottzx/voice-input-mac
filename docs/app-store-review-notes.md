# App Store Review Notes（已填入 App Store Connect）

App 名称：**一芥语音输入法**　Bundle ID：`work.1agents.VoiceInput`　定价：¥6 一次性买断（175 个国家或地区）

## 1. 隐私政策与支持网址（GitHub Pages）
- **Privacy Policy URL**: `https://scottzx.github.io/voice-input-mac/privacy.html`
- **Support URL**: `https://scottzx.github.io/voice-input-mac/`
- **App Privacy（隐私营养标签）**: 已发布为 **No, we do not collect data from this app（不收集任何数据）**
- **年龄分级**: 4+（全部问题均为「否」）
- **内容版权**: 否，此 App 不包含、显示或访问第三方内容
- **类别**: 效率（次要类别：工具）

## 2. 审核备注（App Store Connect › App Review Information › Notes，已填入）

```text
Thank you for reviewing 一芥语音输入法 (Voice Input).

本 App 100% 离线运行。所有语音识别和文字润色都在设备本机用本地模型完成。开发者没有任何服务器接收、处理或保存用户的语音、文本或任何其他用户数据。App 不含账号体系、不含广告 SDK、不含统计或行为分析上报。用户数据（语音、文本、模型下载记录）全部只存在用户自己的设备上。

Privacy summary (for guideline 5.1.1 / 5.1.2):
- Speech recognition: on-device SenseVoice (open-source GGUF model). Audio is captured by AVAudioEngine and passed directly to the local model. No audio leaves the device.
- Optional text polishing: on-device Qwen3 (open-source GGUF model) via llama.cpp. Text is passed directly to the local model. No text leaves the device.
- The ONLY network request this app ever makes is downloading open-source model weights from the public ModelScope mirror, initiated manually by the user from the Settings tab. No user content is involved in that request.
- No analytics, no crash reporting, no advertising, no user accounts, no server-side processing of any kind.
- App Privacy is declared as "No, we do not collect data from this app".

1. Why Background Audio Mode (UIBackgroundModes = audio) is required (Guideline 2.5.4):
   - Voice Input provides a system custom keyboard for continuous offline voice dictation in other apps (e.g. Notes, Messages).
   - iOS keyboard extensions cannot capture microphone audio directly, so the host app maintains an explicit user-started audio session while the user dictates in another app.
   - Microphone use is always visibly indicated by iOS's orange mic indicator and by our Live Activity on the Dynamic Island / Lock Screen, and it shuts down automatically after the user-configurable silence timeout (default 5 minutes).

2. Why Keyboard Full Access (RequestsOpenAccess = true) is requested (Guideline 4.4.1):
   - Full Access is used strictly to exchange on-device transcription results and session status between the keyboard extension and the host app through a shared local App Group container (group.work.1agents.VoiceInput).
   - The keyboard extension makes zero network requests. With Full Access disabled, offline Chinese pinyin typing remains fully usable.

3. Pricing:
   - Paid app, one-time purchase at CNY 6. No subscription, no in-app purchases, no further charges.
   - Family Sharing is enabled: family members can purchase and share this app.

4. Quick test steps for the reviewer:
   1) Launch 一芥语音输入法 -> "设置" tab -> tap "从魔搭极速下载 SenseVoice" to download the open-source offline speech model (241 MB, no login required).
   2) iOS Settings -> General -> Keyboard -> Keyboards -> Add New Keyboard -> 一芥语音输入法 -> turn on "Allow Full Access".
   3) Return to the app -> "语音" tab -> tap "开启后台语音会话" (or tap "开始试写" to test dictation directly in the app).
   4) Open Apple Notes, switch to the 一芥语音输入法 keyboard, tap the mic bar and speak: the recognized text streams straight into Notes while the Live Activity shows the live status.
   5) To verify the offline claim, enable Airplane Mode after the model download completes and repeat step 4 - recognition and polishing keep working with no network.

No demo account is required: the app has no login and no account of any kind.
```

## 3. 商店文案（已填入 1.0 版本页）

- **副标题**：完全离线的语音输入与拼音键盘
- **推广文本**：完全离线的语音输入：语音识别和润色全部在本机完成，服务器不接收、不处理任何用户数据。
- **描述**：见 App Store Connect 1.0 版本页（同样备份在 `docs/app-store-listing.md`）
- **关键词**：`语音输入,输入法,离线,本地模型,拼音键盘,听写,语音转文字,隐私,无广告,买断,中文,麦克风,口述,ASR,Whisper,SenseVoice`
- **技术支持网址 / 营销网址**：`https://scottzx.github.io/voice-input-mac/`
- **版本 / 版权**：1.0 / © 2026 一芥（原构）

## 4. App Store 截屏

`docs/appstore-screenshots/` 已备好 6 张 1179 × 2556（6.1"/6.3" 显示屏）的 PNG，在 App Store Connect 的
1.0 › App 预览和截屏 ›「带灵动岛的 iPhone（中等显示屏）」里拖进去即可：

| 文件 | 内容 |
| --- | --- |
| `01-语音输入.png` | 语音页：后台语音状态 + 现场试麦结果 |
| `02-离线拼音键盘.png` | 拼音键盘（真实键盘渲染 + 说明文案） |
| `03-校对与纠错.png` | 校对页：识别原文 / 润色结果 / 纠错 |
| `04-设置.png` | 设置页 |
| `05-使用指南.png` | 使用指南 |
| `06-空闲状态.png` | 空闲主页 |

## 5. 提交前还差的两步

1. **上传构建版本**：App Store Connect 不接受网页上传，只能用 Xcode / Transporter / API Key。
   本机还没有配置 App Store Connect API Key（`~/.appstoreconnect/voiceinput.env` 与 `AuthKey_*.p8` 都不存在），
   配好后直接 `make ios-testflight` 会上传 Release 包。
2. **选构建并提交审核**：构建处理完成后，在 1.0 版本页的「构建版本」里选中该构建，再点「添加以供审核」。
