# Linggo iOS（原生 SwiftUI 版）

网页版 Linggo 的原生重写，自用、自签名安装，不上架 App Store。

## 目录

| 路径 | 内容 |
|---|---|
| `LinggoCore/` | 纯逻辑 Swift 包（只依赖 Foundation）：FSRS v6 调度（逐位对齐 ts-fsrs v5.4.1）、分句 / 章节识别、音节切分、词缀、词根拆分、词典法中英对齐、组卡、书目搜索、词书解析。`swift test` 可在任何 Mac 上跑 |
| `Linggo/` | App 本体：SwiftData 数据库、朗读引擎、下载、翻译、提醒、全部界面 |
| `Linggo/Resources/Data/` | 由 `scripts/extract-data.mjs` 从网页版 JS 抽出的书目、词库、词典、音节表 |
| `scripts/` | 数据抽取脚本、FSRS / 文本处理的「金标准」生成脚本（用网页版原函数跑出期望值，Swift 测试逐条对照） |
| `project.yml` | XcodeGen 工程描述，CI 上生成 `.xcodeproj`（不入库） |

## 拿到 ipa

每次推送 `ios/**` 都会触发 GitHub Actions 的「iOS build」工作流（macOS 15 + 最新 Xcode）：

1. 跑 `LinggoCore` 的单元测试
2. 生成工程、编译 Release（不签名）
3. 打成 `Linggo-unsigned.ipa`，作为构建产物 **Linggo-unsigned-ipa** 上传

在仓库的 Actions 页面打开对应那次运行，最下面 Artifacts 里下载 zip，解压得到 ipa。

## 自签名安装（三选一）

- **SideStore / AltStore**（免费 Apple ID）：把 ipa 传到手机，在 SideStore/AltStore 里「+」选择它。免费账号 7 天要刷新一次，最多同时 3 个 App。
- **Sideloadly**（电脑）：连上手机，拖入 ipa，填 Apple ID，开始。
- 有付费开发者账号：用 Sideloadly 或 `xcrun` 签成 1 年有效。

后台朗读用的是普通的 `audio` 后台模式，免费签名也能用；没有用 App Groups / 小组件 / 推送服务器（免费签名不方便），复习提醒是本地通知。

## 版本号约定

每次改完代码、推送发布前都要升 `project.yml` 里的 `MARKETING_VERSION`（小修升第三位，新功能升第二位）。
构建号由 CI 自动设成 GitHub Actions 的运行序号，不用手改。设置页「关于」里显示「版本 (构建号)」。

## 本地开发（有 Mac 时）

```bash
cd ios
brew install xcodegen
xcodegen generate
open Linggo.xcodeproj
# 逻辑测试
cd LinggoCore && swift test
```

更新内置书目 / 词库：改了网页版 `script.js` / 词库 JS 后，在仓库根目录跑 `node ios/scripts/extract-data.mjs`。

## 和网页版的差别

- 数据只在本机（SwiftData），没有登录和云同步。网页版的生词可以在「生词本 → ⋯ → 导入 JSON」导进来。
- 阅读设置是全局的，不再跟着每本书走。
- 朗读：系统语音（离线，逐词高亮）或 Kokoro 神经语音（联网）。Edge 语音和 Google TTS 这两个非公开接口没有搬过来。
- 中英对照用 iOS 自带的离线翻译，没装语言包或不支持时联网翻译兜底（可在设置里关掉）。
- 书直接从 Gutenberg / Standard Ebooks 下载，失败才走自建的 Cloudflare Worker；不再用公共 CORS 代理。
- 神经词对齐模型（浏览器内 WASM）没有搬，只保留词典法对齐。
