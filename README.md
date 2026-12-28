<div align="center">

<img src="docs/images/banner.svg" alt="DSH Go Mac — DeepSeek Harness, native on macOS" width="100%">

<br/>

<p>
  <a href="https://github.com/BillWGong/dsh-go-mac/releases/latest"><img src="https://img.shields.io/github/v/release/BillWGong/dsh-go-mac?style=for-the-badge&label=release&color=35E0C8" alt="Latest release"></a>
  <img src="https://img.shields.io/badge/macOS-12%2B%20%C2%B7%20Apple%20Silicon-0B1E2B?style=for-the-badge&logo=apple&logoColor=white" alt="macOS 12+ Apple Silicon">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-AGPL--3.0-6AA8FF?style=for-the-badge" alt="AGPL-3.0"></a>
  <a href="https://github.com/ccch1mneyyy/dsh-go"><img src="https://img.shields.io/badge/upstream-2.3.3-5EEAD4?style=for-the-badge&logo=github&logoColor=white" alt="Upstream 2.3.3"></a>
  <a href="https://github.com/BillWGong/dsh-go-mac/stargazers"><img src="https://img.shields.io/github/stars/BillWGong/dsh-go-mac?style=for-the-badge&color=FEBC2E&label=stars" alt="Stars"></a>
</p>

<p><b>把「运行」当成界面。</b><br/>
面向 macOS 独立设计的桌面 Agent 客户端：本机引擎开箱即用、菜单栏/全局快捷键快速发任务、Mac 操控权限透明、本机与远程主机统一会话。</p>

<p>
<a href="https://github.com/BillWGong/dsh-go-mac/releases/download/v2.4.0/dsh-go-mac-2.4.0-macos-arm64.dmg"><b>下载 DMG（v2.4.0）</b></a> ·
<a href="https://github.com/BillWGong/dsh-go-mac/releases/latest">GitHub Releases</a> ·
<a href="https://github.com/BillWGong/homebrew-tap">brew install --cask BillWGong/tap/dsh-go-mac</a> ·
<a href="https://www.bilibili.com/video/BV1njxJ6WE59/">演示视频</a> ·
<a href="https://dsh.billw.top/">主页</a> ·
<a href="README.en.md">English</a>
</p>

</div>

> [!NOTE]
> **关于上游：** DSH Go Mac 是独立维护的第三方 macOS 客户端，基于 [ccch1mneyyy/dsh-go](https://github.com/ccch1mneyyy/dsh-go) 技术生态，与上游项目及 DeepSeek 官方均无隶属关系。上游 DSH Go 的作者与项目署名、AGPL 许可证始终保持保留。
>
> [![上游 DSH Go](https://img.shields.io/github/stars/ccch1mneyyy/dsh-go?style=for-the-badge&logo=github&label=UPSTREAM%20DSH%20GO)](https://github.com/ccch1mneyyy/dsh-go)

---

## v2.4.0 现已发布 · 强烈建议所有用户更新

**DSH Go Mac v2.4.0 现已发布。强烈建议所有用户更新至 v2.4.0。**

本次更新对 DSH Go Mac 的性能与资源占用进行了大幅优化，显著缩减安装包体积，优化应用启动、引擎初始化与退出流程，并带来全新的桌面功能与多项体验改进。

| | |
| :--- | :--- |
| **体积缩减约 46%** | Full DMG 由 v2.1.1 的 350.9 MB 降至约 191 MB；解压后 App 由 456.9 MB 降至约 249 MB。运行时 xz 压缩、arm64 单架构、裁剪开发文件 |
| **性能与资源占用** | 桌宠浮窗改为图层换帧渲染，空闲 App CPU 约 0.5%（M1 8 GB，3 次中位数）；热启动到窗口约 0.9–1.3 秒，退出约 0.3–1.7 秒，引擎就绪约 4.6 秒 |
| **引擎升级** | 内置运行时 `macos-r9`（DSH `0.3.0-rc.2` + Node.js 24.22.3 + bridge 0.5.0），旧运行时启动时自动升级并保留数据 |
| **蜂巢（Hive）桌面版** | 多 Agent 房间与拓扑图；宽窗口三栏（房间列表 / 当前房间 / 检查器），中等宽度双栏可折叠检查器；房间搜索、未读提示、设备切换、成员与任务查看 |
| **Mission Control 与交付中心** | 集中查看运行中、等待批准/输入、断线、失败、已完成与待验收任务；交付条件以真实文件与命令退出码核验，不信任模型自称完成 |
| **Agent Hub 与外部 Agent 后端** | 同步上游 2.3.3：Agent Hub、ACP / 外部 Agent 后端、多主机与会话、模型渠道、插件与 MCP |
| **公告中心（新）** | 设置 › 公告中心 查看官方与历史公告；重要公告可关闭弹窗提示一次；只读静态数据，不执行脚本、不收集设备信息、与 Insights 无关 |
| **2027 元旦彩蛋（新）** | 2027 年 1 月 1 日首次正常打开时播放一次约 3 秒的元旦动画；轻点或按 Esc 跳过，尊重「减弱动态效果」 |
| **macOS 原生窗口** | 所有页面按 NSWindow 红绿灯实际位置留安全区；透明标题栏、窗口拖动与双击缩放保留；全屏与竖屏版式自动适配 |
| **桌面细节** | 文件与文件夹拖放、剪贴板图片/文件粘贴、登录时自动启动（后台启动不弹窗）；Mac 操控（DSH Computer Use）与通知审批保持可用 |
| **隐私** | DSH Insights 默认关闭：明确开启前不收集、不排队、不上报，也不生成安装标识；关闭、撤回与删除保留 |

**下载**：[GitHub Release v2.4.0（DMG）](https://github.com/BillWGong/dsh-go-mac/releases/download/v2.4.0/dsh-go-mac-2.4.0-macos-arm64.dmg) · [Release 页面与校验值](https://github.com/BillWGong/dsh-go-mac/releases/tag/v2.4.0)（`SHA256SUMS`、`update.json`）。应用内更新会优先读取更新清单并校验 SHA-256。未签名构建首次打开被 Gatekeeper 拦时右键「打开」或执行 `xattr -dr com.apple.quarantine "/Applications/DSH Go Mac.app"`。

**系统要求**：Apple Silicon（arm64）、macOS 12+；Mac 操控（DSH Computer Use）需要 macOS 14+。仅提供内置完整离线运行时的 Full DMG，不提供 Slim 安装包。

**已知限制**：真实增量更新（Sparkle 2）需要 Developer ID 签名与公证，当前项目为 ad-hoc 签名且无签名证书，本版继续使用 SHA-256 校验的完整 DMG 更新；外部 Agent 后端需要本机安装对应 CLI。完整更新内容见 [CHANGELOG](docs/changelog.md)。

> 本版本暂未开发 skydive 服务，请等待下一版本。

---

## v2.1.1：macOS 凭据保存修复

修复 macOS 凭据保存失败（[#7](https://github.com/BillWGong/dsh-go-mac/issues/7)），并纳入 2.1.0 的桌面效率、分发基础设施与品牌一致性升级（2.1.0 因该凭据问题已撤回；2.0.1 为内部测试版）。

| | |
| :--- | :--- |
| **凭据保存修复（#7）** | macOS 的 DeepSeek API Key、自定义 Provider Key 等改走登录钥匙串（`usesDataProtectionKeychain=false`），修复 ad-hoc 签名下 `-34018` 保存失败 |
| **菜单栏 Agent + 快速任务** | 状态栏实时显示回合/耗时/待批准/主机；「快速任务」或全局快捷键 ⌥Space 可把任务发给当前会话或新建对话 |
| **自建下载镜像 + 更新清单** | `dshgomac.lz-s.cn/download/...` 下载镜像与 `/updates/latest.json` 正式清单，应用校验 SHA-256 后安装，GitHub Releases / `update.json` / API / 加速器依次回退 |
| **桌面统一安全区与品牌统一** | 自绘顶栏页面避开红黄绿按钮；导出与系统提示统一为 DSH Go Mac / `dsh-go-mac` |

---

## v2.0.0：DSH 0.3 + 官方自动电脑操作

macOS 版追平上游 `1.6.1 → 1.9.2`，内置运行时升级到 `macos-r8`（DSH `0.3.0-rc.1` + Node.js 24.22.3）。这一版最重要的是把 Mac 操控换成了 DeepSeek 官方的 **Computer Use**：配合 **DeepSeek-V4.1-Flash-1214** 的电脑操作能力，DSH 能看见并操作这台 Mac 上的应用。

| | |
| :--- | :--- |
| **自动电脑操作** | 官方 `DSH Computer Use`：辅助功能树 + 截图，后台点击 / 输入 / 滚动 / 菜单；按应用授权，可随时重置 |
| **DeepSeek 新模型** | V4.1-Flash-1214 专为 computer use 训练，长链路操作更快更稳 |
| **时间线** | 任务与「时间脉络」进度，暂停 / 恢复 / 调优先级 / 留言 |
| **连接器与 MCP** | 全部在 App 内添加、编辑、测试、重连和登录账号 |
| **执行主机** | 对话可指定在本机或已保存的 SSH 电脑上执行 |
| **可视化回复** | 交互卡片、图表、聊天内 HTML 小应用 |
| **输入与阅读** | 全屏编辑、按住说话、8–32 对话字号、年度热力图 |
| **精简模式** | 按需收起伙伴小屋、酒馆、桌宠、鲸屿与社区 |
| **插件市场** | DSH Go 市场 + 社区目录双源，安装量与口碑 |
| **伙伴门廊** | 串门是手机之间的能力，Mac 保留本地界面与记忆 |

完整列表见 [CHANGELOG](docs/changelog.md)。macOS 不提供的功能（实时活动、Android 手机操控、Android Shell、tawcroot、SAF 目录共享、视频壁纸原生播放）会在界面中隐藏或降级。

<p align="center"><img src="docs/images/demo.gif" alt="DSH Go Mac 真实录屏：思考、工具调用、运行详情" width="100%"></p>

<p align="center"><sub>真实录屏，没有加速。一个需要工具调用的任务，从思考到运行详情。</sub></p>

## 它是什么

一个 macOS 客户端，连你现有的 DeepSeek Harness，或者用 App 内置的 Node + DSH 引擎。

它不换引擎，只把**一轮任务的全貌**放到你面前：用时、步骤、改动文件；轨迹、改动、文件、进度、上下文。点「改动」就是 diff，点「轨迹」回看每一步。

![运行详情](docs/images/run-detail.jpg)

## 三个不同

**运行是一等公民。** 聊天流擅长读，不擅长看。审批和提问从消息里浮出来，不藏在第 40 条后面。

**同一个引擎，零迁移。** 首次启动检测本机官方 DSH；连上后读的还是 `~/.dsh`，对话、模型、插件原样都在。也可以切到内置引擎，或远程 SSH / DSH Remote。

![连接官方 DSH](docs/images/official-mode.jpg)

**原生，不是套壳。** Flutter 界面 + Swift 平台层 + 原生 Node。没有 Electron，没有内嵌浏览器。通知上的「允许 / 拒绝」是真的系统通知；窗口、菜单栏、文件面板、PDF、语音和桌宠都是 macOS 原生的。

## 三种连法

| 方式 | 适合 | 说明 |
| :--- | :--- | :--- |
| **本地 DSH · 官方** | 已经装了 DeepSeek Harness | 直接连本机正在运行的官方 DSH，共享对话、模型和插件，不改官方数据 |
| **本地 DSH · 自带** | 想开箱即用 | App 内置 Node 24 + DSH，首次点一下安装约 1 GB 运行时 |
| **远程** | 引擎在别的机器 | SSH / DSH Remote，和手机版一致；手机也可以反过来 SSH 接管这台 Mac 的内置引擎 |

## 安装

```bash
# 一条命令（推荐）
brew install --cask BillWGong/tap/dsh-go-mac

# 或者下载 DMG（Apple Silicon / macOS 12+）
open https://github.com/BillWGong/dsh-go-mac/releases/latest
open "/Applications/DSH Go Mac.app"

# 未签名构建被 Gatekeeper 拦住时
xattr -dr com.apple.quarantine "/Applications/DSH Go Mac.app"
```

首次启动：

- **已在用官方 DSH** → 选「连接官方 DSH · 推荐」，不装运行时
- **想用内置引擎** → 选「本机」，安装运行时
- **连远程** → 选「远程主机」

## 架构

```text
DSH Go Mac
├─ app/lib/                  Flutter 界面（与上游同一份）
│  ├─ macos/                 本机引擎、官方 DSH 发现、窗口版式、手机连接
│  └─ …                      聊天、酒馆、伙伴小屋、插件、分享
├─ app/macos/                Swift 平台层
│  ├─ MacHost.swift          窗口、菜单、深链、MethodChannel
│  ├─ MacNotify.swift        系统通知（可原地允许/拒绝）
│  ├─ MacFiles.swift         文件、另存、PDF、目录
│  ├─ MacVoice.swift         SFSpeechRecognizer + AVAudioEngine
│  └─ MacPetOverlay.swift    桌宠浮窗（序列帧）
├─ runtime/                  构建期：打包 Node + DSH + 补丁链 + bridge
└─ tooling/                  构建、发布与校验脚本
```

平台能力逐项映射，而不是把 Kotlin 翻译成 Swift：

| 能力 | Android 上游 | macOS |
| :--- | :--- | :--- |
| 本机引擎 | PRoot + Ubuntu + Node | 原生 Node 24 + DSH |
| 通知 | NotificationChannel | UNUserNotificationCenter |
| 文件 | SAF / ContentResolver | NSOpenPanel / NSSavePanel |
| PDF | PdfRenderer | PDFKit |
| 语音 | SpeechRecognizer | SFSpeechRecognizer + AVAudioEngine |
| 桌宠 | 悬浮窗 | 无边框 NSPanel + 序列帧 |
| 深链 | Intent filter | NSAppleEventManager / open urls |
| Mac 操控 | 无障碍 | DSH 官方 Computer Use（macOS 14+，见 [说明](docs/macos/mac-control.md)） |

## 状态

| | |
| :--- | :--- |
| ✅ 可以日常用 | 本机引擎、官方直连、远程、通知审批、文件/PDF/语音、桌宠、手机连接、分享卡、应用内更新 |
| ✅ v2.4.0 | 性能与体积优化、引擎 `macos-r9`、蜂巢桌面版、Mission Control、交付中心、Agent Hub、公告中心、2027 元旦彩蛋、原生窗口安全区、Insights 默认关闭 |
| ✅ v2.1.1 | macOS 凭据保存修复（#7）、菜单栏 Agent + ⌥Space 快速任务、下载镜像与更新清单、统一安全区、品牌统一 |
| ✅ v2.0.0 | DSH 0.3、官方自动电脑操作、时间线、连接器与 MCP、执行主机、可视化回复、精简模式、新插件市场 |
| 🚧 还没做 | 签名/公证、Intel 构建、视频壁纸原生播放、Slim 安装包 |
| ❌ 不做 | Intel Mac、Windows |

<details>
<summary><b>常见问题</b></summary>

**和官方客户端是什么关系？** 同一个引擎的另一个客户端。连官方时共用对话、模型和插件，不迁移数据。

**为什么安装包约 190 MB，安装后约 1 GB？** App 自带压缩（xz）的 Node + DSH 运行时和官方 `DSH Computer Use` helper；首次用内置引擎才解包运行时。Mac 操控走内置引擎，官方模式不加载这组工具。

**SSH 主机保存失败？** 远程密钥使用 0600 文件存储（ad-hoc 签名没有 Keychain entitlement），路径在 `~/Library/Application Support/io.github.billwgong.dshgomac/remote-secrets.json`。

**删除对话入口不见了？** 需要内置运行时 `macos-r9`。老用户在 `设置 › 本机引擎` 重新安装一次运行时（可保留对话）；官方模式不支持删除。

**视频壁纸为什么不动？** 原生视频纹理尚未移植到 macOS，显示首帧；图片壁纸和动态帧壁纸正常。

**提示「dsh_go 已损坏」？** 这是 1.5.0 的 DMG 问题，1.5.1 已修复。请下载最新版 v2.4.0；DMG 里是「DSH Go Mac.app」，会直接覆盖旧版本，不必先删。

</details>

<details>
<summary><b>从源码构建 / 测试</b></summary>

```bash
git clone https://github.com/BillWGong/dsh-go-mac.git
cd dsh-go-mac

bash runtime/build-runtime-macos.sh   # 生成内置运行时（约 2–5 分钟）
bash tooling/build-macos.sh --dmg     # 产出 .app 和 DMG

cd app
flutter analyze
flutter test test/macos
flutter test test/chat test/state
```

需要完整 Xcode、Flutter 3.47.x、Apple Silicon、约 8 GB 磁盘。

</details>

---

## 许可与归属

AGPL-3.0。界面来自 [ccch1mneyyy/dsh-go](https://github.com/ccch1mneyyy/dsh-go)（AGPL-3.0），引擎是 [DeepSeek Harness](https://github.com/deepseek-ai/deepseek-harness)，平台层以 Swift 重写。归属见 [NOTICE](NOTICE)。

> 非官方社区项目，与 DeepSeek 无隶属关系。

<p align="center">
  <a href="https://www.star-history.com/#BillWGong/dsh-go-mac&type=date&legend=top-left">
    <picture>
      <source media="(prefers-color-scheme: dark)" srcset="https://api.star-history.com/svg?repos=BillWGong/dsh-go-mac&type=date&legend=top-left&theme=dark">
      <img alt="Star History Chart" src="https://api.star-history.com/svg?repos=BillWGong/dsh-go-mac&type=date&legend=top-left">
    </picture>
  </a>
</p>

<div align="center">

**最重要的事：先给原作者仓库点 star → [ccch1mneyyy/dsh-go](https://github.com/ccch1mneyyy/dsh-go)**

如果这个移植也帮到了你，再给[本项目](https://github.com/BillWGong/dsh-go-mac)点一个。

[![Star the original](https://img.shields.io/github/stars/ccch1mneyyy/dsh-go?style=for-the-badge&logo=github&label=STAR%20THE%20ORIGINAL)](https://github.com/ccch1mneyyy/dsh-go)

</div>
