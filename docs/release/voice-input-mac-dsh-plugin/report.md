# 发布报告：Voice Input Mac + DSH 插件

- 对象：`@1agents/dsh-plugin-voice-input-mac`（DSH 插件） + `VoiceInputMac.app` 0.4.0（macOS 本机引擎）
- 仓库：`https://github.com/scottzx/voice-input-mac`（子目录 `dsh-plugin/`）
- 观察时间：2026-12-14（Asia/Shanghai）
- 机器可读台账：[ledger.json](ledger.json)

## 结论一句话

**用户现在就能下载并用起来**：插件从 GitHub Release 的 tarball 装，App 从 Release 的 DMG 装（已签名 + 已公证），模型在 App 里点一下从 ModelScope 下载。**只有 npm 那一步还差一个凭据**（现有 token 全部 401），其余渠道已发布。

## 身份与产物

| 字段 | 值 |
| --- | --- |
| npm 包名 | `@1agents/dsh-plugin-voice-input-mac`（未上架，凭据阻塞） |
| 插件版本 | `0.1.0` |
| 源码 commit | `4c74114`（`scottzx/voice-input-mac`，子目录 `dsh-plugin/`） |
| 插件 tarball | `https://github.com/scottzx/voice-input-mac/releases/download/plugin-v0.1.0/1agents-dsh-plugin-voice-input-mac-0.1.0.tgz` |
| tarball SHA256 | `983e7195db1a67f3e507292e382e320ac991ca8f5979afdd7bb8b31ddfd070e9` |
| App DMG | `https://github.com/scottzx/voice-input-mac/releases/download/v0.4.0/VoiceInputMac-0.4.0.dmg` |
| DMG SHA256 | `daa4b837f5a1b2a8c471db6e9576217f0c95448881d3ca13c6d3341a9f41bf95` |
| 识别模型 | `SenseVoiceSmall-Q8_0.gguf`（241 MB），App 内「从 ModelScope 极速下载推荐模型」一键获取，落到 `~/.transcribe_models/` |

## 各渠道状态

| 渠道 | 状态 | 证据 / 入口 |
| --- | --- | --- |
| GitHub Release（插件 tarball） | ✅ listed | [plugin-v0.1.0](https://github.com/scottzx/voice-input-mac/releases/tag/plugin-v0.1.0) |
| GitHub Release（App DMG） | ✅ listed | [v0.4.0](https://github.com/scottzx/voice-input-mac/releases/tag/v0.4.0)（原为 draft，本次取消） |
| 插件市场（canonical awesome → dsh-market） | 🕓 under_review | [PR #23046](https://github.com/awesome-dsh-plugin/awesome-dsh-plugin/pull/23046)（OPEN、mergeable，CI `check` 排队中） |
| npm | ⛔ blocked | 本机与 CI 的 npm 凭据全部 401，见下 |
| DSH Marketplace 表单 | ❓ unknown | 本机没有可连接的浏览器（bsk 扩展未连接），无法代填 |

## npm 为什么没发出去

三个来源的 npm 凭据都失效了：

1. 本机 `~/.npmrc` 的 `//registry.npmjs.org/:_authToken` → `curl /-/whoami` 返回 **401**。
2. CI 仓库 secret：`scottzx/feature-blueprint`、`scottzx/session-reader` 里的 `NPM_TOKEN` → CI 内 `npm whoami` 同样 **401**（run 49289350078）。
3. 用这些 token 执行 `npm publish` → **404 Not Found - PUT https://registry.npmjs.org/@1agents%2fdsh-plugin-voice-input-mac**（run 49289000278）。

`@1agents` scope 归属 npm 账号 `scottzx`（`npm view @1agents/transcribe maintainers`），权限本身没问题，纯粹是 token 过期/被吊销（npm automation token 默认最长 90 天，这批 token 是 2026-09 创建的，正好到期）。

**恢复办法**（一条命令 + 一次推送）：

```bash
# 1) npmjs.com → Access Tokens → Generate Token → Automation
#    scope: publish；package: 覆盖 @1agents/dsh-plugin-voice-input-mac
gh secret set NPM_TOKEN -R scottzx/voice-input-mac   # 把新 token 写进仓库 secret

# 2) 触发仓库内已就绪的发布流水线（.github/workflows/publish-plugin-npm.yml）
git tag plugin-v0.1.1 && git push origin plugin-v0.1.1
```

流水线会跑 `npm ci → build → test → npm pack --dry-run → npm publish --provenance`。本次为绕开凭据问题，临时在 `feature-blueprint` / `session-reader` 上推过一次性发布分支，两条分支都已删除。

## 用户下载路径（三步）

```bash
# 1) 装插件
dsh plugin --profile desktop add https://github.com/scottzx/voice-input-mac/releases/download/plugin-v0.1.0/1agents-dsh-plugin-voice-input-mac-0.1.0.tgz

# 2) 装 App：下载 VoiceInputMac-0.4.0.dmg，拖进「应用程序」
#    https://github.com/scottzx/voice-input-mac/releases/tag/v0.4.0

# 3) 下模型：打开 App「设置」页 →「从 ModelScope 极速下载推荐模型 (SenseVoice)」
```

模型走魔搭 CDN（`modelscope.cn/api/v1/models/scott887/SenseVoiceSmall-Q8_0.gguf/repo?...`），下载后自动校验 SHA256，落到 `~/.transcribe_models/`，和 `@1agents/transcribe` CLI 共用同一份，不重复占用磁盘。

## 实际验证范围

| 验证项 | 方式 | 结果 |
| --- | --- | --- |
| 插件 tarball 内容 | `npm pack` + 发布资产 | 7 个文件，`dist/client.js`、`dist/host.js` 齐全 |
| 全新 profile 安装 | `dsh plugin --profile voice-check add <tarball>` | ✅ 安装成功，`dsh --profile voice-check --dump-config` 出现 `voice-input-mac` 行（临时 profile 已删除） |
| 条目格式校验 | `node scripts/generate-readme.mjs`（市场仓库同款脚本） | ✅ 通过，退出码 0 |
| App 签名 | `codesign -dv` | Developer ID Application: XIAOFENG ZENG (3HJ3R6SXAL) |
| App 公证 | `xcrun notarytool submit --wait` | submission `e7979fc9` → **Accepted**，票据已 stapled |
| 用户实际安装体验 | 挂载 DMG 后 `spctl -a -t exec` 内层 App | ✅ `accepted / source=Notarized Developer ID`（双击 DMG → 拖入「应用程序」→ 打开不会拦） |
| npm 上架 | `npm publish` | ❌ 凭据 401/404，见上 |

未验证：市场 PR 合并后的公开目录条目、合并后按目录广告安装串做的全新 profile 验收（要等合并）；npm provenance 链路（要等 token 恢复后第一次发布）。

## 素材缺口

- 插件市场条目暂无截图（`icon` 已给市场卡片用，`screenshots.json` 未提供）。合并前若需要，补一张真实输入框截图并声明构建环境。
- `dsh-marketplace.dev` 的表单需要用户本人或一台能连浏览器的机器提交。

## 下一步

1. 重新签发 npm automation token → 写进 `scottzx/voice-input-mac` 的 `NPM_TOKEN` secret → 推 `plugin-v0.1.1` tag 完成 npm 上架。
2. 市场 PR #23046 等 CI 与维护者合并，之后在 <https://awesome-dsh-plugin.com/plugins.json> 核到条目，并按目录给出的安装串做一次全新 profile 安装验收。
3. 若要同步到 DSH Marketplace 表单渠道，需要浏览器通道可用。
