# 已知问题与限制（2.4.1-rc.2）

本文件记录 2.4.1-rc.2 中确认存在的问题、证据缺口与未验证项，按严重程度排列。
所有结论来自本机实际运行与仓库源码，不把推测写成已确认的根因。

## 1. 更新与升级路径

### 1.1 旧版本 2.1.1 的下载回退依赖 GitHub / gh-proxy.com（已确认）

核查结果（2027-01-01 实测）：

| 地址 | 结果 |
| :--- | :--- |
| `https://dshgomac.lz-s.cn/updates/latest.json` | 200，内容与 v2.4.0 Release 的 `update.json` 一致（可发现 2.4.0） |
| `https://dshgomac.lz-s.cn/download/2.1.1/dsh-go-mac-2.1.1-macos-arm64.dmg` | 200（镜像只有 2.1.1 的文件） |
| `https://dshgomac.lz-s.cn/download/2.4.0/dsh-go-mac-2.4.0-macos-arm64.dmg` | **404** |
| `https://ghfast.top/...` | 无法连接（DNS/超时） |
| `https://gh-proxy.com/...` | 200 |

2.1.1 客户端的默认下载顺序是：自建镜像 `/download/<版本>/<文件>` → GitHub → `ghfast.top` → `gh-proxy.com`。
镜像元数据正常、但 2.4.0 的 DMG 不在镜像里，第一步 404 后回退到 GitHub（国内常慢或不通）与加速器，而 `ghfast.top` 已失效。
新版本（2.4.1）已移除 `ghfast.top` 并停止默认读取已下线的镜像，但这**不会自动修复已安装的 2.1.1**。

**不需要重新构建旧客户端的兼容方案**（需人工在生产镜像执行，本次未改生产）：

1. 把 `dsh-go-mac-2.4.0-macos-arm64.dmg` 与 `SHA256SUMS` 放到镜像的 `/download/2.4.0/` 目录（与 2.1.1 相同的布局）；或
2. 在镜像上为 `/download/<版本>/<文件>` 增加规则：找不到本地文件时 302 到
   `https://github.com/BillWGong/dsh-go-mac/releases/download/v<版本>/<文件>`（302 而非 301，便于以后撤回）。

两种做法都只改分发配置，不触碰客户端；完成后 2.1.1 的首次下载尝试即成功。

### 1.2 Slim 安装包未作为正式资产发布

`tooling/build-macos.sh --slim` 可用（去掉内置运行时归档，首次安装时按需下载），但 2.4.1-rc.2 的交付目录里 Slim DMG 属于测试产物，尚未作为正式 Release 资产发布。

## 2. 稳定性与遥测证据缺口

- **`unknown` 错误 99,962 次 / 23 台安装**（生产快照）：其中大部分来自 2.1.1。2.1.1 的错误分类只有粗粒度类别，且没有去重前的原始堆栈，无法归因到具体代码路径。2.4.0 起已有 `flutter_framework / dart_unhandled / native / platform_channel / runtime / engine / network / update / authentication / storage / unknown` 的分类与 60 秒同类节流；2.4.1 起 `cua_exec / cua_ok` 也有真实触发点。**现有数据不足以确认 `unknown` 的根因**，需要 2.4.1 用户开启统计后观察新分类分布。
- **2,936 次 Flutter 错误 / 2 台安装**：按隐私设计不上传原始错误文本，仅上传分类与代码位置；在没有那两台设备的本地日志前无法确认根因。2 台安装的集中报错更像是某条路径的循环错误（被 60 秒节流压缩后仍有 2,936 次），但这是推测，不是结论。
- **2.4.0 的 9 安装日 / 3 异常日**：`abnormal_exit` 只说明上次进程没有走正常退出路径（崩溃、强制退出、断电或被系统结束），无法区分。2.4.1 修复了任务在断线/重启后卡在「运行中」的问题，但不会减少 `abnormal_exit` 计数；需要结合用户反馈判断是否为强退。
- **crash-free 口径**：`无异常退出占比` 是「未记录异常退出的安装 / 近 30 日活跃安装」，不是崩溃率；未知错误次数不等于崩溃数。

## 3. 测试基线

- **Golden 测试字体渲染差异（既有，非本次引入）**：在本机（macOS 27.3、Flutter 3.47.7、Noto CJK 测试字体）上，`test/chat/activity_strip_golden_test.dart` 等 golden 用例失败（191 个失败集中在 golden 用例）。在未修改的 `main`（956ca526）worktree 上复现同样失败；差异图显示文字字形栅格化不同、布局与形状一致。**未批量更新 golden 文件**。
- **tooling Python 测试**：`python3 -m unittest discover -s tooling -p 'test_*.py'` 在系统 Python 3.9.6 上有 4 个既有失败（`build_number.py` 使用 `X | None` 语法需要 3.10+、`test_release_assets` 缺少 `apk_delta` 模块路径、`Path.hardlink_to` 需要 3.9+ 的较新补丁、`AGENTS.md` 文档卫生检查引用被 gitignore 的 `manifest.json`）。本次新增的 `tooling/test_build_macos_arch.py` 4 项通过。
- **未运行全量 2,000+ 测试**：本次执行了 `test/macos`、`test/insights`、`test/update`（非 golden）、`test/chat`（失败项均为 golden）与定向的生命周期测试；其余目录未逐一执行。
- **需要外部条件的测试标为 NOT VERIFIED**：真实模型 API、外部 Agent CLI、真实 SSH 主机、Intel 真机、Apple Developer 证书/公证。

## 4. 架构与 Intel

- **无 Intel 真机证据**：x64 构建链路（运行时、打包、CI 任务、架构校验）已实现并在 Apple Silicon 上交叉构建；Rosetta 下的 x64 运行验证见 `INTEL_COMPATIBILITY.md`。没有在真实 Intel Mac 上启动、安装运行时、执行任务，因此不宣称 Intel 已完成真机验收。
- **Rosetta 提示**：Apple Silicon 上以 x64 进程运行时每个版本提示一次，不阻断。
- **运行时架构校验**：manifest 未写 `abi` 的旧运行时不做拒绝（保持兼容）；写了 `abi` 且与进程不一致时在安装和启动前拒绝。

## 5. 签名与分发

- 2.4.1-rc.2 为 **ad-hoc 签名、未经 Apple 公证**，`spctl` 会拒绝；首次打开需右键「打开」或 `xattr -dr com.apple.quarantine`。未绕过任何系统安全检查。
- 没有 Developer ID 证书，无法验证 Gatekeeper 放行、公证与 Hardened Runtime 下的更新流程。

## 6. 其他

- **Skydive for Mac**：默认关闭，不提供云端功能，本轮未扩展。
- **DSH Insights 指标**：`firstSuccessfulTaskLatencySeconds` 与 `remoteTaskSuccessRate` 当前无法从已存数据计算（无时间戳、无远程任务失败事件），Dashboard 显示「不可计算」并给出原因。
- **CI 配额**：`test/v2.4.1-rc.1` 的两次 `build-macos` 运行因请求 `macos-26` runner 而取消（15 分钟内没有分配 runner）；新工作流改用 `macos-15`，本次未在 Actions 上触发（本地构建为主）。
