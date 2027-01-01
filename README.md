<p align="center">
  <img src="app/macos/Runner/Assets.xcassets/AppIcon.appiconset/app_icon_256.png" alt="" width="88">
</p>

<h1 align="center">DSH Go Mac</h1>

<p align="center">
  <b>让 DeepSeek Harness 在 Mac 上帮你写代码。</b><br>
  按 <kbd>⌥</kbd> <kbd>Space</kbd> 发起任务，在菜单栏看进度，回来审查改动。
</p>

<p align="center">
  <a href="https://github.com/BillWGong/dsh-go-mac/releases/download/v2.4.0/dsh-go-mac-2.4.0-macos-arm64.dmg"><img src="docs/images/readme/download.svg" alt="下载 DSH Go Mac v2.4.0 完整安装包" width="196"></a>
  <br>
  <sub>v2.4.0 · Apple Silicon · macOS 12+ · 191 MB</sub>
</p>

<p align="center">
  <a href="https://dsh.billw.top/">官网</a>　·　<a href="https://www.bilibili.com/video/BV1njxJ6WE59/">看演示</a>　·　<a href="https://github.com/BillWGong/dsh-go-mac/releases/latest">版本与校验</a>　·　<a href="README.en.md">English</a>
</p>

<p align="center">
  <img src="docs/images/readme/workspace.webp" width="100%" alt="DSH Go Mac 运行一个 Python 进度条脚本。左边是终端输出与 progress.py 的改动，右边是耗时和工具调用记录。">
  <br>
  <sub>一次真实任务。左边看运行结果，右边展开每一步，点「改动」查看文件差异。</sub>
</p>

## 为什么选 DSH Go Mac

上游 DSH Go 本身也有 macOS 应用。DSH Go Mac 是独立维护的 Mac 客户端，重点补上「在 Mac 上把一件事交给 Agent 做完」的桌面体验：

- **快速任务**：<kbd>⌥</kbd> <kbd>Space</kbd> 唤起，任务交给本机或远程主机执行，窗口可以关掉，进度留在菜单栏。
- **Mission Control 与交付中心**：集中看等待批准、等待输入、运行中、断线、失败、已完成和待验收的任务；交付条件用真实文件和命令退出码核验，不采信模型自称完成。
- **原生通知审批**：审批请求直接出现在系统通知上，允许或拒绝都不必切回窗口。
- **Hive 桌面版式**：宽窗口三栏、中等宽度双栏，房间、成员、任务与设备检查器同屏。
- **DSH Insights 默认关闭**：未明确开启前不收集、不排队、不上传，也不生成安装标识。
- **独立的更新与构建链路**：自己验证 DMG 的 SHA-256，按架构构建，按低内存设备优化。

功能对照与差异记录在 [docs/macos/README.md](docs/macos/README.md)。

## 下载与平台支持

| 安装包 | 架构 | 说明 | 状态 |
| :--- | :--- | :--- | :--- |
| [dsh-go-mac-2.4.0-macos-arm64.dmg](https://github.com/BillWGong/dsh-go-mac/releases/download/v2.4.0/dsh-go-mac-2.4.0-macos-arm64.dmg) | arm64 | 完整版，内置离线运行时 | 已发布 |
| [Homebrew Cask](https://github.com/BillWGong/homebrew-tap) | arm64 | `brew install --cask BillWGong/tap/dsh-go-mac` | 已发布 |
| Intel（x64）安装包 | x64 | v2.4.1 起构建链路支持 `--arch x64`，测试包状态见 [Issue #10](https://github.com/BillWGong/dsh-go-mac/issues/10) | 测试中 |
| Slim 安装包（按需下载运行时） | arm64 / x64 | `--slim` 构建可用，尚未作为正式资产发布 | 计划中 |

系统要求：Apple Silicon（arm64）与 macOS 12+；Mac 操控（DSH Computer Use）需要 macOS 14+。v2.4.0 为临时签名、未经 Apple 公证，首次打开被 Gatekeeper 拦截时右键「打开」，或执行：

```bash
xattr -dr com.apple.quarantine "/Applications/DSH Go Mac.app"
```

## 开始使用

下载安装包，把 **DSH Go Mac** 拖进「应用程序」。第一次打开时，选择让任务在哪里运行。

- **第一次用 DSH**，选「本机」解压内置引擎，再配置模型。无需另装 Node.js。
- **Mac 上已有官方 DSH**，连接它就能沿用已有对话、模型和插件。使用期间请保持官方 DSH 运行。
- **项目在另一台电脑上**，通过 SSH 或 DSH Remote 连接远程主机，任务会在那台机器上执行。

内置引擎可以离线安装，连同 App 共占约 1 GB。使用云端模型仍需联网，并按模型服务商的要求登录或配置 API Key。

## 试试截图里的任务

打开一个空的本地项目，在当前会话按 <kbd>⌥</kbd> <kbd>Space</kbd>，把这段话贴进「快速任务」。

> 在当前目录新建 progress.py，用 Python 3 在终端模拟下载进度。每半秒打印一行，从 5% 到 100%，共 20 行。只用标准库，不要真的下载文件。写完后运行脚本，确认输出有 20 行。

如果想让交付中心检查文件，发送前展开「添加交付条件」，填入 `progress.py`。也可以添加自己的验收命令，例如 `test -s progress.py`，检查文件是否非空。

- **任务进行中**，在菜单栏看进度。需要批准时，可以直接从系统通知允许或拒绝操作。
- **回来检查结果**，在「轨迹」里看 Agent 执行过的命令，在「改动」里逐行核对代码。文件检查只确认本次任务创建或修改了文件，程序行为还要看运行结果。

<details>
<summary>查看应用操作演示</summary>

![从提出任务到查看工具调用和运行结果的 DSH Go Mac 录屏](docs/images/demo.gif)

</details>

## 原生 macOS 集成

| 能力 | 说明 |
| :--- | :--- |
| 原生窗口与菜单 | AppKit 窗口、透明标题栏、红绿灯安全区、原生菜单、⌘, 设置、退出确认 |
| 菜单栏 Agent | 任务进度常驻菜单栏，关窗后继续执行；支持登录时启动（macOS 13+，后台启动不弹窗） |
| 全局快捷键 | <kbd>⌥</kbd> <kbd>Space</kbd> 快速任务 |
| 系统通知审批 | 通知上直接允许或拒绝工具调用，不需要切回窗口 |
| 文件与剪贴板 | 文件/文件夹拖放、剪贴板图片与文件粘贴、Finder 集成、PDF 预览 |
| 语音与桌宠 | 系统语音、桌宠浮窗（图层换帧渲染） |
| 性能模式 | 最小性能模式与自动档，按内存压力、热状态和窗口状态调整效果 |
| 更新 | 内置 DMG 更新器，打开安装包前重新校验 SHA-256 |

## Agent Hub 与 Hive

**Agent Hub** 可以接入外部 Agent 后端（ACP、外部 CLI）。使用前需要在执行任务的主机上安装对应 CLI，应用只负责发现与连接。

**蜂巢（Hive）** 按房间组织多位 Agent。宽窗口下，左侧切换房间，中间看消息和协作关系，右侧检查设备、成员和任务。房间搜索、未读提示、设备切换与多 Agent 行为沿用上游实现。

## Mission Control 与交付中心

**Mission Control** 把等待批准、需要输入、正在执行、断线、失败、已完成与待验收的任务放在一起，状态与聊天页面保持一致：

- 断线只标记为「连接中断」，不会当成完成；重连后按 Host 的真实状态恢复，或者结算。
- 用户取消与失败分开记录；应用重启后，上次未结束的任务显示为「连接中断」，不会永久留在「运行中」。
- 关闭 DSH Insights 后任务生命周期完全不受影响。

**交付中心**在任务结束后检查交付条件：期望创建或更新的文件、需要通过的构建或测试命令。文件只认本次任务窗口内真实发生的变化，命令只认退出码 0；远程主机的任务在本机无法核验，会明确标为未验证。

## 本机与远程工作流

- **本机**：内置 DSH 运行时（Node.js + DSH + bridge），也可以直连 Mac 上已有的官方 DSH。
- **SSH**：通过内置 SSH 客户端连接远程主机，使用同一套会话、审批与终端。
- **DSH Remote**：中继 / WebRTC 隧道连接，远程会话可备份与核对。
- 多主机切换、设备管理、会话搜索与安全删除与上游共享实现一致。

## 性能与低内存设备

- 提供「最小性能模式」与自动档；自动档按物理内存分档、热状态与内存压力决定效果强度，手动偏好优先。
- v2.4.0 在同一台 M1 8 GB Mac 上的实测（来自 v2.4.0 更新日志）：热启动到窗口出现约 0.9–1.3 秒，正常退出约 0.3–1.7 秒且不残留后台进程，引擎就绪约 4.6 秒；空闲 App CPU 约 0.5%，引擎空闲 CPU 0%。
- 完整版安装包约 191 MB，解包后的 App 约 249 MB，内置运行时解包约 713 MB；Slim 构建可按需下载运行时。

不同机器与系统版本的结果会有差异；本项目不发布未经实测的性能数字。

## 安装

### 安装包

1. 下载对应架构的 DMG，核对 SHA-256（见下一节）。
2. 打开 DMG，把 **DSH Go Mac** 拖进「应用程序」。
3. 首次打开时按提示选择本机引擎、官方 DSH 或远程主机。

### Homebrew

```bash
brew install --cask BillWGong/tap/dsh-go-mac
```

### 核对下载

把 `shasum -a 256` 的结果与同一版本的 [SHA256SUMS](https://github.com/BillWGong/dsh-go-mac/releases/download/v2.4.0/SHA256SUMS) 对照，不一致时请勿打开：

```bash
shasum -a 256 dsh-go-mac-2.4.0-macos-arm64.dmg
```

### 从源码构建

需要完整 Xcode、Flutter 3.47.7、Node.js、npm 和 Python 3。首次构建需要联网下载运行时依赖。

```bash
git clone https://github.com/BillWGong/dsh-go-mac.git
cd dsh-go-mac
bash runtime/build-runtime-macos.sh              # 本机架构；或 ARCH=x64
bash tooling/build-macos.sh --dmg                # 或 --arch x64 / --slim
cd app
flutter analyze --no-fatal-infos
flutter test test/macos
```

## 架构兼容性

| 运行环境 | 支持 | 说明 |
| :--- | :--- | :--- |
| Apple Silicon 原生（arm64） | 正式支持 | 默认发行架构 |
| Apple Silicon + Rosetta 2（x64 进程） | 可用，首次提示一次 | 原生运行更快、更省电；提示里可直接退出并重新打开 |
| Intel Mac（x64 原生） | 2.4.1 起测试 | 需要 x64 安装包（x64 运行时 + x64 应用）；只有 arm64 运行时的安装包会在启动前明确阻止并给出发布页入口 |
| 未知 / 其他架构 | 不猜测 | 按未知处理，不启动不匹配的二进制 |

应用在安装或启动运行时前核对运行时 manifest 的 `abi` 与当前进程架构；不一致时拒绝启动并提示安装对应架构的安装包。诊断信息里可以看到硬件架构、应用/进程架构、运行时架构与转译状态。

## 隐私与 DSH Insights

- 默认关闭：未在「设置 → 隐私与分享」明确开启前，不收集、不排队、不上传，也不生成安装标识。
- 开启后只发送白名单内的聚合信息：版本、系统大版本、进程与硬件架构、功能使用次数、任务成功/失败/取消次数、更新阶段、错误类别（不含原始错误文本）。
- 不采集聊天内容、提示词、文件路径与文件名、命令、密钥、主机名，不增加设备指纹，保留小样本抑制。
- 可以随时关闭、撤回授权，并查看或删除已保存的数据；关闭后核心功能完全正常。

更多说明见 [docs/macos/README.md](docs/macos/README.md)。

## 与上游的关系

DSH Go Mac 是第三方 macOS 客户端，由 [BillWGong](https://github.com/BillWGong) 独立维护：

- 基于 [ccch1mneyyy 与贡献者开发的 DSH Go](https://github.com/ccch1mneyyy/dsh-go)（AGPL-3.0），共享 Flutter 界面、协议包与运行时补丁链。
- 使用 [DeepSeek Harness](https://github.com/deepseek-ai/deepseek-harness) 引擎。
- 与上游团队及 DeepSeek 均无隶属关系；macOS 平台层、快速任务、Mission Control、交付中心、Insights 与更新链路由本项目维护。

## Roadmap

- **v2.4.1（测试中，RC）**：任务生命周期在断线与重连后的结算、Insights 覆盖率与指标口径、更新源清理、Intel x64 构建参数化与运行时架构校验。
- **Intel（x64）**：构建链路已参数化；测试包验证完成前不标为正式支持。
- **Skydive for Mac**：Beta，默认关闭，当前不提供云端功能。
- **上游同步**：按上游版本逐文件合并，保留 Mac 独占能力与品牌。

## 参与贡献

- 提交前请阅读 [CONTRIBUTING.md](CONTRIBUTING.md) 与 [AGENTS.md](AGENTS.md)。
- 最小验证：`git diff --check`、`cd app && flutter analyze --no-fatal-infos`、相关 `flutter test`；运行时与工具脚本改动跑 `python3 -m unittest discover -s tooling -p 'test_*.py'`（需要 Python 3.10+）。
- Bug 请附 macOS 版本、芯片架构、应用版本与复现步骤；不要在 Issue 里粘贴 API Key 或私人聊天内容。

## 招募维护者

项目由一人维护，欢迎参与：

- macOS 原生（Swift / AppKit）与 Flutter 桌面体验改进；
- Intel（x64）真机验证与性能测试；
- 文档、用户指南与中英文翻译校对；
- Issue 分类与复现。

有意者请在 Issue 或 Discussion 里说明擅长的方向。

## 许可证与致谢

- 本项目以 [AGPL-3.0](LICENSE) 发布（`sdk/`、`examples/` 为 MIT）。
- 上游 DSH Go、DeepSeek Harness 及其依赖的许可与署名见 [NOTICE](NOTICE) 与 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。
- 感谢 [ccch1mneyyy](https://github.com/ccch1mneyyy) 与 DSH Go 贡献者、[DeepSeek](https://github.com/deepseek-ai) 与 DeepSeek Harness 团队。

[更新日志](docs/changelog.md) · [反馈问题](https://github.com/BillWGong/dsh-go-mac/issues/new/choose) · [安全说明](SECURITY.md) · [品牌素材](ASSETS.md)
