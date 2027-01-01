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

## 开始使用

下载 [Mac 安装包](https://github.com/BillWGong/dsh-go-mac/releases/download/v2.4.0/dsh-go-mac-2.4.0-macos-arm64.dmg)，把 **DSH Go Mac** 拖进「应用程序」。也可以用 Homebrew 安装。

```bash
brew install --cask BillWGong/tap/dsh-go-mac
```

**需要 M 系列 Mac。** 当前正式版不支持 Intel，[适配进度见 #10](https://github.com/BillWGong/dsh-go-mac/issues/10)。v2.4.0 使用临时签名，未经 Apple 公证。首次打开前可核对 [SHA-256](https://github.com/BillWGong/dsh-go-mac/releases/download/v2.4.0/SHA256SUMS)。

第一次打开时，选择让任务在哪里运行。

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

## 在 Mac 上协作与审批

**Mission Control** 把等待批准、需要输入和正在执行的任务放在一起。打开「交付中心」，可以按任务查看本机文件和验收命令的退出码。远程主机上的文件需要在远端核实。

**蜂巢（Hive）** 按房间组织多位 Agent。宽窗口下，左侧切换房间，中间看消息和协作关系，右侧检查设备、成员和任务。通过 **Agent Hub** 接入外部 Agent 时，需要先在执行任务的主机上安装对应的 CLI。

**Mac 操控** 可让 Agent 在授权范围内操作应用。需要内置引擎和 macOS 14 或更高版本。屏幕录制与辅助功能权限属于 **DSH Computer Use**，可在「设置 → Mac 操控」管理。[查看权限说明](docs/macos/mac-control.md)

## 常见问题

<details>
<summary>怎么核对下载的安装包？</summary>

在下载目录执行以下命令，将结果与同一版本的 [SHA256SUMS](https://github.com/BillWGong/dsh-go-mac/releases/download/v2.4.0/SHA256SUMS) 对照。校验不一致时请勿打开。

```bash
shasum -a 256 dsh-go-mac-2.4.0-macos-arm64.dmg
```

</details>

<details>
<summary>为什么对话已经结束，任务还显示「运行中」？</summary>

v2.4.0 有时没有同步回合结束状态。请先检查对话里的命令输出和实际文件，避免重复执行任务。[跟踪修复进度](https://github.com/BillWGong/dsh-go-mac/pull/11)

</details>

<details>
<summary>哪些数据会发给 DSH Insights？</summary>

产品统计默认关闭。开启前不会生成安装标识、收集或排队上传统计事件。开启后会发送版本、功能使用次数、错误类别等统计，不包含聊天内容、文件和账号信息。可以在「设置 → 隐私与分享」关闭并删除数据。

这个开关只影响产品统计。模型服务、远程主机和插件仍会处理你交给它们的内容。

</details>

<details>
<summary>怎么从源码构建？</summary>

在 Apple Silicon Mac 上准备完整 Xcode、Flutter 3.47.7、Node.js、npm 和 Python 3。首次构建需要联网下载运行时依赖。

```bash
git clone https://github.com/BillWGong/dsh-go-mac.git
cd dsh-go-mac
bash runtime/build-runtime-macos.sh
bash tooling/build-macos.sh --dmg
cd app
flutter analyze --no-fatal-infos
flutter test test/macos
```

[Flutter 界面](app/lib/) · [Swift 平台层](app/macos/Runner/) · [运行时打包](runtime/build-runtime-macos.sh) · [构建流程](.github/workflows/build-macos.yml)

</details>

## 项目与致谢

DSH Go Mac 由 [BillWGong](https://github.com/BillWGong) 独立维护，基于 [ccch1mneyyy 与贡献者开发的 DSH Go](https://github.com/ccch1mneyyy/dsh-go)，使用 [DeepSeek Harness](https://github.com/deepseek-ai/deepseek-harness) 引擎。本项目是第三方 macOS 客户端，与上游团队及 DeepSeek 均无隶属关系。

[更新日志](docs/changelog.md) · [反馈问题](https://github.com/BillWGong/dsh-go-mac/issues/new/choose) · [AGPL-3.0](LICENSE) · [项目归属](NOTICE) · [品牌素材](ASSETS.md) · [第三方许可](THIRD_PARTY_NOTICES.md)
