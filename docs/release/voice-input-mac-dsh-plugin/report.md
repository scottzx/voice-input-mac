# 发布报告：Voice Input Mac + DSH 插件

- 对象：`@1agents/dsh-plugin-voice-input-mac`（DSH 插件） + `VoiceInputMac.app` 0.4.0（macOS 本机引擎）
- 仓库：`https://github.com/scottzx/voice-input-mac`（子目录 `dsh-plugin/`）
- 最近更新：2026-12-14 21:28（Asia/Shanghai）
- 机器可读台账：[ledger.json](ledger.json)

## 结论

**全部发布完成，用户可以用一条命令装上。** npm 已上架（`0.1.1`，带 SLSA provenance），App 的 DMG 已签名 + 已公证，模型在 App 里一键从 ModelScope 下载。插件市场 PR 已提交，等维护者合并。

## 用户怎么下载（三步）

```bash
# 1) 装插件（npm，与插件市场同一安装串）
dsh plugin --profile desktop add @1agents/dsh-plugin-voice-input-mac
```

2) 装 App：下载 [`VoiceInputMac-0.4.0.dmg`](https://github.com/scottzx/voice-input-mac/releases/download/v0.4.0/VoiceInputMac-0.4.0.dmg)，双击挂载后拖进「应用程序」（Developer ID 签名 + Apple 公证，Gatekeeper 直接放行）。

3) 下模型：打开 App「设置」页 → **「从 ModelScope 极速下载推荐模型 (SenseVoice)」**（约 241 MB，落到 `~/.transcribe_models/`，与 `@1agents/transcribe` CLI 共用同一份）。

## 各渠道状态

| 渠道 | 状态 | 入口 |
| --- | --- | --- |
| npm | ✅ verified | [@1agents/dsh-plugin-voice-input-mac](https://www.npmjs.com/package/@1agents/dsh-plugin-voice-input-mac) `0.1.1` |
| GitHub Release（插件 tarball） | ✅ verified | [plugin-v0.1.0](https://github.com/scottzx/voice-input-mac/releases/tag/plugin-v0.1.0) |
| GitHub Release（App DMG） | ✅ verified | [v0.4.0](https://github.com/scottzx/voice-input-mac/releases/tag/v0.4.0) |
| 插件市场（canonical awesome → dsh-market） | 🕓 under_review | [PR #23046](https://github.com/awesome-dsh-plugin/awesome-dsh-plugin/pull/23046) |
| DSH Marketplace 表单 | ❓ unknown | 本机无可用浏览器，未提交 |

## 版本与产物

| 项 | 值 |
| --- | --- |
| npm 最新版 | `0.1.1`（`dist.shasum` = `e9fae54972948a5f44fcf0cb1f663c9579e37f94`） |
| 源码 commit | `6e0ad7f`（`0.1.1`），`38557d2`（`0.1.0`） |
| 插件 Release tarball | `0.1.0`，SHA256 `938bf364cf670b4fd1ed997645ee11989fd36991fde3e737c020cfc23011736e`，SHA1 `f9ad43cc…`（= npm `0.1.0` 的 `dist.shasum`，两处字节一致） |
| App DMG | `0.4.0`，SHA256 `daa4b837f5a1b2a8c471db6e9576217f0c95448881d3ca13c6d3341a9f41bf95` |
| 识别模型 | `SenseVoiceSmall-Q8_0.gguf`，约 241 MB，魔搭 CDN，下载后校验 SHA256 |

## 这一轮修掉的三个真问题

发布过程中撞到三个不是"token 过期"的坑，都已修掉并验证：

1. **`runs-on: macos-14` 不被支持** —— GitHub 报 `The configuration 'macos-14-arm64-us-default' is not supported`。改回 `ubuntu-latest`。
2. **`npm ci` 在 linux 上必然 EBADPLATFORM** —— 包自己声明了 `os: darwin, cpu: arm64`，安装自己会被拒。根因是 `dsh-plugin/dist/` 被 `.gitignore` 里的 `dist/` 误伤（那条本意是忽略根目录的 DMG）。已把规则收窄成 `/dist/`，`dist/` 纳入版本控制，流水线改用零依赖的 `node --test`。
3. **pnpm 元数据缓存导致装到旧版** —— 首次验证时 `dsh plugin add` 装到了 `0.1.0`。这不是我们的 bug，但用户升级时会遇到，已在验证流程里加上清缓存步骤。

## 发布流水线（已就绪）

`.github/workflows/publish-plugin-npm.yml`，推 `plugin-v*` tag 触发：

```bash
npm version patch
git tag plugin-vX.Y.Z && git push origin plugin-vX.Y.Z
```

CI 会校验 tag 与 `package.json` 版本一致、确认 `dist/` 已提交、跑 10 个单测、`npm pack --dry-run`，然后 `npm publish --access public --provenance`。

## 实际验证范围

| 验证项 | 方式 | 结果 |
| --- | --- | --- |
| npm 上架 | `curl registry` + `npm view` | ✅ `latest=0.1.1` |
| SLSA provenance | attestation endpoint | ✅ 200，`slsa.dev/provenance/v1` |
| CI 发布链路 | tag 触发 run 49296153241 | ✅ 全绿，含 Publish |
| 全新 profile 安装 | `dsh plugin --profile final-check add @1agents/dsh-plugin-voice-input-mac` | ✅ 装到 `0.1.1`，`dist/client.js` 含 `priority -1` 与 `resetSpans`，`--dump-config` 出现 `voice-input-mac` |
| Release 产物一致性 | 下载后比对 SHA1 | ✅ 等于 npm `dist.shasum` |
| App 签名 | `codesign -dv` | ✅ Developer ID: XIAOFENG ZENG (3HJ3R6SXAL) |
| App 公证 | `notarytool submit --wait` + `spctl` | ✅ submission `e7979fc9` Accepted；DMG 内 App `accepted / Notarized Developer ID` |
| 市场条目格式 | `node scripts/generate-readme.mjs` | ✅ 退出码 0 |

未验证：市场 PR 合并后的公开目录条目、合并后按目录广告安装串的验收（要等合并）；插件在真实 DSH 页面里的运行时表现（本机 bsk 无浏览器连接，无法读取页面控制台）。

## 下一步

1. 等 PR #23046 通过 CI 并被合并；之后在 <https://awesome-dsh-plugin.com/plugins.json> 核到条目，按目录给出的安装串做一次全新 profile 验收。
2. 如需铺 DSH Marketplace 表单渠道，需要一台能连浏览器的机器。
3. 后续发版：`npm version patch` + 推 tag，CI 自动完成。
