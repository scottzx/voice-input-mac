# Voice Input for Mac

本机离线语音输入。菜单栏常驻，热键打开听写后，按音量 VAD 自动切段，每段用 `transcribe.cpp` 的 SenseVoiceSmall 在 Metal 上识别，再粘贴到当前光标。音频不出本机，也不接 1Agents。

## 行为

1. **单击左 ⌘**：切换持续听写开关。
2. **长按左 ⌘**：按住期间听写，松开结束。
3. **单击或双击右 ⌥**：让大模型整理当前 App 里选中的文字，没有选区时会提示先选中。
4. 音量超过环境底噪 → 开始录一段。
4. 静音超过约 550 ms → 这一段结束，立即识别并 `⌘V` 到当前 App。上一句识别时仍可继续说下一句。
5. 菜单「开始持续听写」和单击右 ⌥ 相同。热键需要辅助功能权限。
6. 菜单里可选麦克风（系统默认 / 内置 / 蓝牙 / USB）。AirPods 戴上或摘下后列表会自己更新。
7. 单击或双击右 ⌥ 的整理功能需要在设置里启用并填写 OpenAI 兼容的 Base URL / API Key / 模型名（OpenAI、DeepSeek、Moonshot、自建网关、本地 Ollama 兼容入口都可以）。
8. 设置最底部显示当前安装的版本号，可选中复制，便于确认升级结果和反馈问题。

默认模型：`SenseVoiceSmall-Q8_0.gguf`（中英日韩，单段最长约 28 秒）。默认采用共享轻量化打包（应用包仅约 7.4 MB），运行时自动与 1Agents 工具生态（如 `@1agents/transcribe` CLI）共享 `~/.transcribe_models/` 目录中的模型。若本机尚未就绪，设置面板中支持一键从 ModelScope 国内镜像源极速下载并校验。若需构建含离线权重的独立包，可执行 `BUNDLE_MODEL=1 make app`。

## 要求

- Apple Silicon，macOS 14+
- Swift 5.9+（Xcode CLT）
- 工作区里的 `TranscribeKit`（本仓库的 `../../../工具应用/TranscribeKit`，自带预编译的 `Vendor/TranscribeCpp.xcframework`）
- 仅 `make native`（从源码重编框架）才需要：cmake、ninja 和本机 `transcribe.cpp`（旧开发机上曾放在 `1agents/_archive/1agents_app/reference_repo/transcribe.cpp`）

运行时模型查找顺序：
用户在设置里选的模型 → `$VOICE_INPUT_MODEL` → 应用包内置模型（若有） → 统一共享模型 `~/.transcribe_models/` → 本机 Application Support / `~/.voice_input_mac` / `~/.1agents` / 开发目录。
若上述路径均未检测到，应用可在设置面板中一键极速拉取并自动加载。

## 构建

```bash
cd 1agents/apps/voice_input_mac
make            # 编译应用（复用 TranscribeKit 自带的预编译框架）
make native     # 可选：从 transcribe.cpp 源码重编 macOS xcframework
make run        # 打开 VoiceInputMac.app
make test
make install    # 拷到 ~/Applications/VoiceInputMac.app，给别人先用这版
make dmg        # 打成 dist/VoiceInputMac-<version>.dmg，拖进「应用程序」即可
make signed-dmg # Developer ID 签名后的 dmg（给外人装还要公证）
make release-dmg # 签名 + 公证，别人双击就能装
```

对外分发前先存公证密码（Apple ID 的 App 专用密码，不是登录密码）：

```bash
xcrun notarytool store-credentials VoiceInputNotary \
  --apple-id "xiaofeng.zeng@qq.com" \
  --team-id "3HJ3R6SXAL" \
  --password "xxxx-xxxx-xxxx-xxxx"
```

`make native` 会编 ggml/Metal，大概几分钟，只在需要更新底层推理库时执行；平时改 Swift 只跑 `make app`。

## iOS

`iOS/` 是同一套离线语音加拼音键盘，装到自己的 iPhone 上用。日常用 USB：

```bash
make ios-deploy          # 编译并安装到 IOS_DEVICE_UDID 指定的手机
```

Tailscale OTA（`:8466` → 本机 `127.0.0.1:18466`）默认不开，用完就关。需要临时给手机或 iPad 装一版时：

```bash
make ios-ota             # 归档 → 发行证书导出 → 打包 → 把 8466 指到本机服务
```

`make ios-ota` 依赖 `make ios-ipa`，会先起本机的文件服务（`package_ios_ipa.py --serve-only`）再指向它。如果服务没起，手动补：

```bash
python3 scripts/package_ios_ipa.py --serve-only --host 127.0.0.1 --port 18466
```

装的时候在设备 Safari 里打开 `https://scott-mac.tailfb4720.ts.net:8466/`，点安装链接走 `itms-services`。

**首次装某台新设备前，先把它的 UDID 注册进描述文件**（Ad Hoc 必须列出设备 UDID，否则设备报「无法验证完整性」）：

```bash
make ios-adhoc-profile UDID=<设备UDID>
```

UDID 用 `idevice_id -l`（libimobiledevice）或 Xcode 的 Devices 窗口取，格式是 25 位带横线，
例如 `00008103-0012195222A3001E`。iOS 16+ 设置里显示的 40 位十六进制值是 EUDID，后台不收。

注册后要**重新导出**（描述文件的设备集变了）：`make ios-ota`。设备第一次装侧载应用还需要
在「设置 › 通用 › VPN 与设备管理」里信任开发者证书，并按提示开启开发者模式。

关掉：

```bash
tailscale serve --https=8466 off
# 结束 package_ios_ipa.py --serve-only 进程
```

其它端口上的 Tailscale 代理不要动。`dist/ios-ota/` 只是上次打出来的安装包，服务停了就打不开。

**OTA 包必须用 Ad Hoc 签名。** 开发证书（Apple Development）签的包设备会报「无法验证完整性」；
App Store 分发描述文件也不行，它只授权从 App Store 安装。`make ios-ota` 用
`iOS/ExportOptions-OTA.plist` 走 archive + exportArchive（`method=ad-hoc`），导出的是
Apple Distribution 证书 + Ad Hoc 描述文件（列出设备 UDID）。

另外 manifest 里的 `bundle-version` 必须等于 App 的 `CFBundleVersion`（构建号），
不是营销版本号，否则 iOS 同样拒装。

设备族由 `IOS_TARGETED_DEVICE_FAMILY` 控制，默认 `1`（仅 iPhone）。OTA 构建用 `1,2` 同时支持 iPad。
App Store 上架包保持默认 `1`，因为支持 iPad 会在上架时要求补 iPad 截图。

自定义 transcribe.cpp 路径：

```bash
make native TRANSCRIBE_CPP=/path/to/transcribe.cpp
```

## 权限

- **麦克风**：第一次开始听写时系统会问。
- **辅助功能**：要把字写进其它 App，需要在「系统设置 › 隐私与安全性 › 辅助功能」里勾选 VoiceInputMac。没有这项权限时仍会识别，只是粘贴失败。
- 每次用临时 ad-hoc 签名打包，系统都会把它当成新应用。`make` 会尽量用本机的 `Apple Development` 证书签名，这样重新编译后不用再授权。如果刚换过签名方式，需要**去掉勾选再重新勾选一次**。

应用是 `LSUIElement`，Dock 里没有图标，只在菜单栏。

## 目录

```text
Sources/VoiceInputCore   VAD、采集、模型定位、识别、粘贴、热键
Sources/VoiceInputMac    菜单栏、状态浮层、设置
Vendor/                  本地编出来的 CTranscribe.xcframework（不入库）
```
