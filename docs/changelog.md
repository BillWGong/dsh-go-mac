# 更新日志 · Changelog

每个版本先中文、后英文。发版时把对应版本的正文（不含版本标题）作为 Release 正文，见 `docs/release.md`。

## 2.4.1-rc.3 · 2027-01-01

### 中文

**DSH Go Mac v2.4.1-rc.3（测试版本，不是正式发布）**

本版本是 2.4.1 的第三个测试候选，重点是运行时安装可靠性、启动性能、诊断与任务中心体验，并补齐可复现的 Insights 部署包与镜像同步工具。测试版本不会推送给正式用户。

#### 运行时安装与下载

- **修复失败安装破坏已有运行时**：下载失败、校验失败或解压失败发生在替换旧运行时之前时，不再删除现有可用运行时及其数据；只有本次安装已移走旧运行时后才回滚到备份。
- **下载健壮性**：连接/空闲超时（15s / 30s）、瞬时错误（5xx/429/408、网络中断、响应不完整）自动重试一次，404 等确定性失败立即切换下一个来源；截断的响应不会落盘。
- **磁盘空间预检**：安装前按归档 + 解压体积检查可用空间，不足时立即失败并给出本地化提示，不改动现有安装。
- **Slim 安装说明**：下载阶段显示「正在下载运行环境」与下载体积/进度；下载失败、校验失败分别给出明确的重试提示，不再笼统显示「解压时出错」。
- **诊断码**：新增 `diag_runtime_disk_space`，运行时安装失败按原因归类（下载、校验、解压、磁盘空间、架构不符）。

#### 性能

- 首帧前的 macOS 平台调用并行执行，并在 `runApp` 之前提前启动内置引擎，让 Node 启动与首帧、启动动画重叠。
- 引擎启动环境启用 V8 编译缓存（`NODE_COMPILE_CACHE=<runtime>/tmp/node-compile-cache`）。
- 就绪后置的手机连接与诊断发布移出启动关键路径。

#### 任务中心与交付中心

- 任务状态区分「重连中」（当前进程流断开，可随快照恢复）与「已中断」（应用退出时尚未结束，结果未知，不再被新回合结算）。
- 任务卡片显示所属会话、工作区、最近活动时间、已执行时长，以及当前等待原因或错误摘要；点击卡片或按钮返回原会话。
- 交付物实时显示本机状态：在磁盘（可显示）、已删除或移动、无法访问；缺失文件不再提供无效按钮。
- 交付中心新增「打开原工作区」「返回原会话」，并对 Git 仓库内的改动文件提供只读的差异查看。

#### 诊断与稳定性

- 固定诊断码 25 个（含 `diag_runtime_disk_space`），首次即报、窗口内去重合并并限流；新增错误大类 `error_runtime_install`、`error_engine_process`、`error_bridge`、`error_model_request`、`error_dart`、`error_native`，系统主动退出单列为 `system_quit`。
- 隐私版本更新为 `2027-01-01`，Insights 服务端与 Dashboard 同步支持新的诊断码与口径。

#### 版本号与更新

- `CFBundleShortVersionString` 改为纯数字 `2.4.1`，`CFBundleVersion` 为构建号 `8`，用户可见版本写入 `DSHUserVersion`（`2.4.1-rc.3`）；版本排序为 `2.4.1-rc.2 < 2.4.1-rc.3 < 2.4.1 < 2.4.2`，并兼容旧版四段式版本号（`2.4.1.2`）。
- 新增镜像同步工具 `ops/mirror/sync.py`（校验 → 上传 → 本地/HTTP 复核 → 原子更新 `latest.json`，支持 dry-run、回滚与幂等重跑）及 nginx 兼容配置（严格白名单与固定目标重定向）。

#### 构建、测试与交付

- 构建脚本修复 bash 3.2 下变量后紧跟全角字符的解析问题；运行时构建脚本同样修正。
- CI 固定测试字体版本、运行 tooling 测试与运行时原生模块验证（arm64 与 Rosetta x64）。
- Insights 新增可复现部署包（`npm run package`，固定 `SOURCE_DATE_EPOCH` 时字节一致）与本地 SQLite 演练（`npm run rehearse`，29 项检查）。

### English

**DSH Go Mac v2.4.1-rc.3 (test candidate, not a public release)**

The third test candidate for 2.4.1 focuses on runtime installation reliability, startup performance, diagnostics and the task center, and adds a reproducible Insights deployment package and mirror sync tool. Test candidates are not pushed to regular users.

#### Runtime install and downloads

- **Fixed failed installs destroying a working runtime**: a download, checksum or extraction failure before the old runtime is moved aside no longer deletes the existing runtime or its data; rollback only removes a tree this install created.
- **Download robustness**: connect/idle timeouts (15s / 30s), one retry for transient errors (5xx/429/408, network drops, short bodies), immediate fallback on deterministic failures such as 404, and no partial file left behind.
- **Disk-space precheck**: the install checks free space for the archive plus the unpacked runtime before writing anything, fails fast with a localized message and leaves an existing install untouched.
- **Slim install copy**: the download phase says it is downloading the runtime and shows size/progress; download and checksum failures get their own retry guidance instead of a generic "couldn't extract".
- **Diagnostics**: new `diag_runtime_disk_space`; install failures are classified by cause (download, checksum, extraction, disk space, architecture).

#### Performance

- macOS platform calls before the first frame run in parallel, and the bundled engine starts before `runApp` so Node boot overlaps the first frame and launch animation.
- The engine launch environment enables the V8 compile cache (`NODE_COMPILE_CACHE=<runtime>/tmp/node-compile-cache`).
- Phone attach and diagnostics publishing moved off the readiness path.

#### Mission Control and Deliverables

- Task states now distinguish "Reconnecting" (live stream dropped, recoverable from a snapshot) from "Interrupted" (the app quit before the task ended; outcome unknown, never settled by a new turn).
- Task cards show session, workspace, last activity, elapsed time, and the current waiting reason or error summary; clicking the card or its button returns to the original conversation.
- Deliverables show their real state on this Mac: on disk (revealable), moved or deleted, or not accessible; missing files no longer offer a dead button.
- The Deliverables tab adds "Open workspace" and "Return to conversation", and a read-only diff for changed files in a Git work tree.

#### Diagnostics and stability

- 25 fixed diagnostic codes (including `diag_runtime_disk_space`), first occurrence reported immediately, repeats folded and rate-limited; new coarse categories `error_runtime_install`, `error_engine_process`, `error_bridge`, `error_model_request`, `error_dart`, `error_native`, and `system_quit` kept separate from abnormal exits.
- Privacy version is now `2027-01-01`; the Insights server and dashboard understand the new codes and definitions.

#### Version numbering and updates

- `CFBundleShortVersionString` is numeric `2.4.1`, `CFBundleVersion` is build `8`, and the user-facing version lives in `DSHUserVersion` (`2.4.1-rc.3`); ordering is `2.4.1-rc.2 < 2.4.1-rc.3 < 2.4.1 < 2.4.2`, still parsing legacy four-part versions (`2.4.1.2`).
- New mirror sync tool `ops/mirror/sync.py` (verify, upload, re-verify locally and over HTTP, atomically update `latest.json`; dry-run, rollback, idempotent) and an nginx compatibility config with a strict allowlist and fixed redirect target.

#### Build, tests and delivery

- Build scripts fixed for bash 3.2 where a variable is followed directly by a full-width character; same fix in the runtime build script.
- CI pins test fonts, runs tooling tests and verifies native runtime modules on arm64 and Rosetta x64.
- Insights ships a reproducible deployment package (`npm run package`, byte-identical with a fixed `SOURCE_DATE_EPOCH`) and a local SQLite rehearsal (`npm run rehearse`, 29 checks).

## 2.4.1-rc.2 · 2027-01-01

### 中文

**DSH Go Mac v2.4.1-rc.2（测试版本，不是正式发布）**

本版本是 2.4.1 的第二个测试候选，重点修复任务生命周期、Insights 统计口径与更新链路，并为 Intel（x64）构建做准备。测试版本不会推送给正式用户：应用内更新只读取正式 Release。

#### 任务生命周期与稳定性

- **断线与重连**：流断开时，运行中的任务标为「连接中断」而不是卡在「运行中」；重连后按 Host 的快照恢复——回合仍在运行则继续，已在断线期间结束则按真实结果结算，找不到结束记录的回合不会计为完成。
- **应用重启**：上次未结束的任务（运行中、等待批准、等待输入）一律显示为「连接中断」，不再永久保留不存在的运行中任务；重启前的任务不会被同一会话里的新回合误结算。
- **单次结算**：同一个终态即使被两个事件同时报告也只结算一次；用户取消、失败与完成分别记录。
- **状态一致**：Mission Control 与聊天页面同步显示「运行中 / 等待批准 / 等待输入 / 连接中断」。
- **不依赖统计开关**：关闭 DSH Insights 后，任务生命周期仍完整工作。

#### DSH Insights

- **首次事件持久化**：`first_send`、`first_reply`、`first_task_done` 只记一次，并在重启后保持；发送队列期间新增的事件不会在确认后被误删。
- **升级与结果对账**：同一安装的同日升级快照不重复累计；任务结果只匹配到真正发送过的安装与日期。
- **Computer Use**：`cua_exec` 与 `cua_ok` 现在由真实的 Computer Use 工具调用与其自身结果触发；失败的调用只计入执行次数。
- **指标与覆盖率**：Dashboard 新增「关键指标」与「遥测覆盖率（按客户端版本）」，每项指标附分子、分母、样本量与充分性；缺失信号显示为「不可计算」而不是 0。Copy for AI 同步包含这些口径与限制说明。

#### 更新

- 移除已失效的公共加速器 `ghfast.top`（2026-11 起持续 403，随后无法解析），下载回退只保留可用的 `gh-proxy.com`。
- 默认更新源不再读取已下线的自建镜像，只比较 GitHub 清单、GitHub API 与公共加速器。
- 旧版本（2.1.1）的升级路径核查结果与镜像兼容方案见 `INSIGHTS_MIGRATION.md` 与 `KNOWN_ISSUES.md`。

#### 构建与架构

- 运行时与打包脚本支持按目标架构构建：`ARCH=x64 bash runtime/build-runtime-macos.sh`、`bash tooling/build-macos.sh --arch x64 --dmg`，产物为 `runtime-<arch>.tar.xz` 与 `dsh-go-mac-<版本>-macos-<arch>[-slim].dmg`。
- 安装或启动运行时前核对 manifest 的 `abi` 与当前进程架构，不一致时拒绝启动并给出明确提示；Computer Use helper 路径按进程架构解析，不再写死 `darwin-arm64`。
- 只有安装包内置的运行时与当前进程架构一致时，Intel Mac 才进入主界面；否则显示不受支持页并提供打开发布页的入口。
- CI 改为独立架构任务（arm64 / x64）、按架构隔离的运行时缓存、DMG 挂载与架构校验、SHA-256 与构建元数据；Runner 使用实际可分配的 `macos-15`。

#### 文档

- 中英文 README 重构：产品定位、下载与平台支持、原生集成、Mission Control 与交付中心、本机与远程工作流、性能与低内存设备、安装、架构兼容性、隐私、与上游关系、路线图、贡献与维护者招募。

#### 系统要求与安装

- 需要 Apple Silicon（arm64）与 macOS 12+；Mac 操控（DSH Computer Use）需要 macOS 14+。
- 构建为 ad-hoc 签名、未经 Apple 公证：首次打开被 Gatekeeper 拦截时右键「打开」，或执行 `xattr -dr com.apple.quarantine "/Applications/DSH Go Mac.app"`。
- 测试包 SHA-256 见随附的 `SHA256SUMS` 与 `BUILD_INFO.json`。

### English

**DSH Go Mac v2.4.1-rc.2 (test candidate, not a public release)**

This is the second test candidate for 2.4.1. It focuses on the task lifecycle, Insights definitions and the update path, and prepares Intel (x64) builds. Test candidates are not pushed to regular users: in-app updates only read public releases.

#### Task lifecycle and stability

- **Disconnect and reconnect**: losing the stream marks a running task "disconnected" instead of leaving it "running"; after reconnecting, the Host's snapshot decides — the turn keeps running, or settles with its real outcome if it ended while away, and a turn with no end record is never counted as completed.
- **App restart**: tasks that were still active (running, waiting for approval, waiting for input) load as "disconnected" instead of staying running forever; tasks from before the restart are not settled by a new turn in the same session.
- **Single settlement**: the same terminal state settles once even when two events report it; user cancellation, failure and completion are recorded separately.
- **Consistent state**: Mission Control mirrors the chat screen's running / waiting-for-approval / waiting-for-input / disconnected state.
- **Independent of telemetry**: turning DSH Insights off leaves the task lifecycle fully working.

#### DSH Insights

- **First-use milestones persist**: `first_send`, `first_reply` and `first_task_done` are recorded once and survive restarts; events added while a batch is in flight are no longer dropped by its acknowledgement.
- **Upgrade and outcome reconciliation**: same-day upgrade snapshots from one install do not accumulate twice; task outcomes only match installs and days that actually sent.
- **Computer Use**: `cua_exec` and `cua_ok` now come from real Computer Use tool calls and their own results; a failed call only counts as an execution.
- **Metrics and coverage**: the dashboard adds "Key metrics" and "Telemetry coverage by client version", each metric with numerator, denominator, sample size and sufficiency; a missing signal reads "not computable" instead of 0. Copy for AI includes these definitions and limits.

#### Updates

- Dropped the dead public accelerator `ghfast.top` (403 since 2026-11, then no longer resolving); `gh-proxy.com` remains the fallback.
- The default update source no longer reads the retired self-hosted mirror and compares only the GitHub manifest, the GitHub API and the public accelerator.
- The old-client (2.1.1) upgrade path audit and mirror compatibility plan are in `INSIGHTS_MIGRATION.md` and `KNOWN_ISSUES.md`.

#### Build and architecture

- Runtime and packaging scripts are parameterized per target architecture: `ARCH=x64 bash runtime/build-runtime-macos.sh` and `bash tooling/build-macos.sh --arch x64 --dmg`, producing `runtime-<arch>.tar.xz` and `dsh-go-mac-<version>-macos-<arch>[-slim].dmg`.
- Before installing or starting a runtime the app compares the manifest's `abi` with the process architecture, refuses a mismatch with a clear message, and resolves the Computer Use helper per process architecture instead of a hard-coded `darwin-arm64`.
- An Intel Mac only enters the app when the bundled runtime matches its architecture; otherwise it shows the unsupported screen with a link to the releases page.
- CI now has independent per-architecture jobs (arm64 / x64), architecture-isolated runtime caches, DMG mount and architecture verification, SHA-256 and build metadata, on the `macos-15` runner that is actually allocated.

#### Documentation

- Bilingual README redesign: positioning, download and platform support, native integration, Mission Control and Deliverables Center, local and remote workflows, performance and low-memory Macs, installation, architecture compatibility, privacy, upstream relationship, roadmap, contributing and maintainer recruitment.

#### Requirements and installation

- Apple Silicon (arm64) and macOS 12+; Mac Control (DSH Computer Use) requires macOS 14+.
- Ad-hoc signed and not notarized by Apple: if Gatekeeper blocks the first open, right-click → Open, or run `xattr -dr com.apple.quarantine "/Applications/DSH Go Mac.app"`.
- Test build checksums are in the accompanying `SHA256SUMS` and `BUILD_INFO.json`.

## 2.4.0 · 2026-12-28

### 中文

**DSH Go Mac v2.4.0 现已发布**

**强烈建议所有用户更新至 v2.4.0。**

本次更新对 DSH Go Mac 的性能与资源占用进行了大幅优化，显著缩减安装包体积，优化应用启动、引擎初始化与退出流程，并带来全新的桌面功能与多项体验改进。

#### 性能与资源占用

- **安装包体积缩减约 46%**：完整安装包（Full DMG）由 v2.1.1 的 350.9 MB 降至约 191 MB；解压后的 App 本体由 456.9 MB 降至约 249 MB。内置运行时改用 xz 压缩并裁剪 source map、类型声明、非 arm64 预编译等开发文件，同时按 Apple Silicon 单架构构建。
- **更低的空闲资源占用**：桌宠浮窗改为图层换帧渲染，不再每帧重绘整张位图；在同一台 M1 8 GB Mac 上实测，空闲 App CPU 降至约 0.5%（3 次中位数），引擎空闲 CPU 为 0%。
- **更快的启动与退出**：同一台机器实测，热启动到窗口出现约 0.9–1.3 秒，正常退出约 0.3–1.7 秒且不残留后台进程，引擎就绪（bridge 可用）约 4.6 秒。
- **引擎升级**：内置运行时升级到 `macos-r9`（DSH `0.3.0-rc.2` + Node.js 24.22.3 + bridge 0.5.0）；旧版运行时在启动时自动升级，并保留 `home` 里的对话、插件与设置。

#### 新功能

- **蜂巢（Hive）桌面版**：多 Agent 房间与蜂巢拓扑图；宽窗口三栏（房间列表 / 当前房间 / 检查器），中等宽度双栏并可折叠检查器；支持房间搜索、未读提示、设备切换与成员、任务、动态查看，保留现有审批、远程设备与多 Agent 行为。
- **Mission Control 与交付中心**：集中查看运行中、等待批准、等待输入、断线、失败、已完成与待验收任务；快速任务可填写交付条件（期望生成或更新的文件、需通过的构建或测试命令），任务结束后以真实文件与命令退出码核验，不信任模型自称完成。
- **Agent Hub 与外部 Agent 后端**：同步上游 2.3.3 的 Agent Hub、ACP / 外部 Agent 后端、多主机与会话、模型渠道、插件与 MCP 等共享能力。
- **公告中心**：设置 › 公告中心可浏览官方公告与历史公告，未读提示克制；重要公告以可关闭的弹窗提示一次，支持标为已读、关闭与不再提醒。公告是只读静态数据，不执行脚本、不收集设备信息，与 Insights 无关。
- **2027 元旦彩蛋**：2027 年 1 月 1 日当天第一次正常打开应用时播放一次约 3 秒的元旦动画（2026 → 2027）；轻点任意处或按 Esc 可跳过，尊重「减弱动态效果」设置，登录项后台启动时不弹出。
- **桌面细节**：文件与文件夹拖放、剪贴板图片/文件粘贴、登录时自动启动（macOS 13+，后台启动不弹窗）；Mac 操控（DSH Computer Use）与系统通知审批保持可用。

#### 体验与修复

- **macOS 原生窗口**：所有页面统一按 NSWindow 原生窗口按钮（红绿灯）的实际位置留出安全区，不再遮挡标题、返回按钮与侧栏；透明标题栏、窗口拖动与双击缩放保留，全屏与竖屏版式自动适配。
- **更新系统**：使用内置 DMG 更新器，打开安装包前重新校验 SHA-256；保留自建更新源、GitHub Releases 与加速器回退。
- **隐私**：DSH Insights 默认关闭——未在「设置 › 隐私与分享」中明确开启前不收集、不排队、不上报，也不生成安装标识；关闭、撤回与删除能力保留。
- **修复**：修复蜂巢在 Mac 上退回手机布局、弹窗尺寸被全局上限压缩、macOS 回车发送偏好迁移、引擎退出清理等问题。

#### 系统要求与安装

- 需要 Apple Silicon（arm64）与 macOS 12+；Mac 操控（DSH Computer Use）需要 macOS 14+。
- 构建为 ad-hoc 签名、未经 Apple 公证：首次打开被 Gatekeeper 拦截时右键「打开」，或执行 `xattr -dr com.apple.quarantine "/Applications/DSH Go Mac.app"`。
- 安装包 SHA-256 见 Release 的 `SHA256SUMS` 与 `update.json`。本版本仅提供内置完整离线运行时的 Full DMG，不提供 Slim 安装包。

本版本暂未开发 skydive 服务，请等待下一版本。

### English

**DSH Go Mac v2.4.0 is now available.**

**We strongly recommend that all users update to v2.4.0.**

This release brings major performance and resource usage improvements, a significantly smaller installer, optimized startup and shutdown, and a range of new desktop features and refinements.

#### Performance and resource usage

- **Installer about 46% smaller**: the full DMG drops from 350.9 MB in v2.1.1 to about 191 MB, and the unpacked app from 456.9 MB to about 249 MB. The bundled runtime now uses xz compression, ships arm64-only, and leaves out source maps, type declarations and other development files.
- **Lower idle resource usage**: the desktop pet overlay swaps layer contents instead of redrawing the bitmap every frame; on the same M1 8 GB Mac, idle app CPU measured about 0.5% (median of 3 runs), with the engine at 0%.
- **Faster startup and shutdown**: on the same machine, warm launch to the window takes about 0.9–1.3 s, a normal quit about 0.3–1.7 s with no leftover processes, and the engine bridge is ready in about 4.6 s.
- **Engine upgrade**: the bundled runtime moves to `macos-r9` (DSH `0.3.0-rc.2` + Node.js 24.22.3 + bridge 0.5.0); an older runtime upgrades automatically on launch while keeping conversations, plugins and settings in `home`.

#### New features

- **Hive for the desktop**: multi-agent rooms with the hive map; three columns on wide windows (rooms / current room / inspector), two columns with a collapsible inspector on medium widths; room search, unread marks, device switching, and member, task and activity inspection; existing approvals, remote devices and multi-agent behaviour are preserved.
- **Mission Control and Deliverables**: one view of running, waiting-for-approval, waiting-for-input, disconnected, failed, completed and ready-for-review tasks. Quick Task accepts optional delivery conditions (files to create or update, build or test commands) and verifies them through real files and command exit codes — never on the model's claim alone.
- **Agent Hub and external agent backends**: upstream 2.3.3's Agent Hub, ACP / external agent backends, multi-host and sessions, model providers, plugins and MCP shared capabilities.
- **Announcement Center**: Settings › Announcements lists official and past announcements with a restrained unread mark; important ones open a closable dialog once and can be marked read, closed or muted. The feed is read-only static data — no scripts, no device information, independent of Insights.
- **2027 New Year moment**: on the first normal launch on 1 January 2027, a ~3 s greeting plays once (2026 → 2027); click anywhere or press Esc to skip, reduce-motion is respected, and login-item background launches stay quiet.
- **Desktop details**: drag and drop of files and folders, clipboard image/file paste, and start at login (macOS 13+, quiet in the background); Mac Control (DSH Computer Use) and notification approvals remain available.

#### Refinements and fixes

- **Native macOS windows**: every page now uses the real NSWindow traffic-light geometry as its safe area, so titles, back buttons and sidebars are never covered; the transparent title bar, window dragging and double-click zoom stay, and full screen and phone layout adapt automatically.
- **Updater**: the built-in DMG updater re-verifies SHA-256 before opening the disk image; the self-hosted feed, GitHub Releases and accelerators remain as fallbacks.
- **Privacy**: DSH Insights is off by default — nothing is collected, queued or sent (and no install id exists) until it is explicitly turned on in Settings › Privacy & Sharing; turning it off, withdrawing and deleting remain available.
- **Fixes**: Hive falling back to the phone layout on Mac, dialogs squeezed by the global width cap, migration of the Return-to-send preference on macOS, and engine cleanup on quit.

#### Requirements and installation

- Apple Silicon (arm64) and macOS 12+; Mac Control (DSH Computer Use) requires macOS 14+.
- Builds are ad-hoc signed and not notarized by Apple: if Gatekeeper blocks the first open, right-click → Open, or run `xattr -dr com.apple.quarantine "/Applications/DSH Go Mac.app"`.
- SHA-256 checksums are in `SHA256SUMS` and `update.json` on the release. Only the full offline-runtime DMG is published; there is no Slim installer.

Skydive is not developed in this release; please wait for the next version.

## 2.1.1 · 2026-12-19

### 中文

**DSH Go Mac 2.1.1：修复 macOS 凭据保存失败（#7），并包含 2.1.0 的全部桌面升级。** 2.1.0 因下述凭据问题已撤回，2.1.1 是 2.1 系列首个正式公开版本。

#### 修复

- **修复 macOS 上 DeepSeek API Key / 自定义 Provider Key 等凭据无法保存（[#7](https://github.com/BillWGong/dsh-go-mac/issues/7)）**：ad-hoc 签名的 macOS 构建没有 Data Protection Keychain 所需的 entitlement，`flutter_secure_storage` 默认走 Data Protection Keychain 时 `SecItemAdd` 返回 `-34018`。`AppSecureStorage` 现在为 macOS 传入 `MacOsOptions(usesDataProtectionKeychain: false)`，改用登录钥匙串；伙伴语音设置中直接使用 `FlutterSecureStorage()` 的同类问题一并修正。保存失败时会把底层错误记录到日志（不含密钥内容），便于排查。
- 新增针对上述问题的回归测试：校验 macOS 的 read/write/delete/readAll 均携带 `usesDataProtectionKeychain=false`，且底层错误原样抛出。

#### 2.1.0 已包含的新功能与改进

- **菜单栏 Agent + 快速任务（⌥Space）**：状态栏实时显示当前回合、耗时、待批准数量与主机；新增「快速任务」入口与全局快捷键 ⌥Space，可把一句话发送到当前会话，或新建对话发送并直接跳到进度页面。所有状态来自真实运行时会话，不读取剪贴板、屏幕或其他应用内容，不绕过任何审批。
- **自建下载镜像与正式更新清单**：`https://dshgomac.lz-s.cn/download/<版本>/<文件>` 下载镜像与 `https://dshgomac.lz-s.cn/updates/latest.json` 更新清单，应用默认优先查询镜像清单与镜像下载，GitHub Release `update.json`、REST API 与既有加速器依次回退；所有下载仍校验 SHA-256。GitHub Releases 继续作为公开发布与备用渠道。
- **桌面统一安全区**：所有自绘顶栏页面统一使用 `dshPagePadding`，返回按钮与页面标题不再与红黄绿窗口按钮重叠；窗口拖动、双击缩放、⌘, 设置、居中玻璃弹层一并保留。
- **品牌统一**：鲸屿海报印章、截图/长图导出文件名、分享码文件名、分享导出 metadata、远端主机说明与系统权限提示统一为 **DSH Go Mac** / `dsh-go-mac`；上游 DSH Go 署名、AGPL 许可证、`dshgo://` 与 `.dshgo` 兼容格式保持不变。
- **DSH Insights 默认开启**：新安装与升级用户（此前未做过选择）自动加入，首次启动流程展示用途、数据类别与关闭/删除方式；明确关闭/拒绝或删除过数据的用户保持关闭；遥测标识升级为 `2.1.1-mac`。
- **首次启动下载来源确认、设置与关于页、鲸屿静态 3D 渲染预览**：同 2.1.0。

#### 已知限制

- **真实增量更新（Sparkle 2）暂未上线**：项目当前为 ad-hoc 签名（`CODE_SIGN_IDENTITY = "-"`），本地钥匙串无 Developer ID 签名证书，仓库未配置签名/公证 secrets，安装包未经 Apple 公证。缺少这些条件时接入 Sparkle 2 / EdDSA 增量更新无法安全验证更新包身份，因此本版本继续使用 SHA-256 校验的完整 DMG 更新 + 自建更新清单；待具备 Developer ID 证书、Hardened Runtime 与公证流水线后再落地 Sparkle 2 与真实 delta。
- **上游 Agent Hive / 蜂巢未移植**：上游 2.1.x 的蜂巢依赖新版 `agent-host` 运行时的 `lib/hive/*` 流/房间协议与跨设备节点；本项目内置运行时仍为 DSH `0.3.0-rc.1`（web profile），不含 Hive 协议。本版本不添加占位入口或伪造功能，蜂巢留待同步运行时后再移植。
- 鲸屿实时 3D 交互场景、完整的多窗口/Inspector 布局重构与部分上游新功能列入后续版本路线图。

### English

**DSH Go Mac 2.1.1 fixes macOS credential saving (#7) and includes every desktop upgrade from 2.1.0.** 2.1.0 was withdrawn because of the credential bug below; 2.1.1 is the first public 2.1 release.

#### Fixes

- **macOS could not save the DeepSeek API key / custom provider keys ([#7](https://github.com/BillWGong/dsh-go-mac/issues/7))**: ad-hoc signed macOS builds lack the entitlement required by the Data Protection Keychain, so `flutter_secure_storage` failed with `-34018` (`errSecMissingEntitlement`). `AppSecureStorage` now passes `MacOsOptions(usesDataProtectionKeychain: false)` on macOS to use the login keychain; the companion voice settings that called `FlutterSecureStorage()` directly were fixed the same way. Save failures now log the underlying error without logging any secret value.
- Added regression tests: macOS read/write/delete/readAll all carry `usesDataProtectionKeychain=false`, and the underlying error still propagates.

#### Everything new in 2.1.0

- **Menu-bar agent + Quick Task (⌥Space)**: the status item shows the real running turn, elapsed time, pending approvals and host; Quick Task or ⌥Space sends a task to the current chat or creates a new chat and jumps to its progress. State comes from live runtime sessions; no clipboard, screen or other app content is read, and no approval is bypassed.
- **Self-hosted download mirror & update feed**: `https://dshgomac.lz-s.cn/download/<version>/<file>` serves installers and `https://dshgomac.lz-s.cn/updates/latest.json` carries the installer SHA-256 and size. The app checks the mirror feed first, then GitHub `update.json`, REST API and existing accelerators as fallbacks; GitHub Releases remains the public publishing channel. Every download is SHA-256 verified.
- **Unified desktop safe area**: every custom-top-bar page uses `dshPagePadding`, so back buttons and titles never overlap the traffic lights; window drag, double-click zoom, ⌘, Settings and centered glass sheets stay.
- **Brand consistency**: Whale Island poster stamp, screenshot/long-image export filenames, share-code filenames, share metadata, remote-host copy and permission prompts now say **DSH Go Mac** / `dsh-go-mac`; upstream credit, AGPL and `dshgo://` / `.dshgo` compatibility stay intact.
- **DSH Insights on by default**: fresh installs and upgrades without a previous choice auto-enroll; an explicit decline or deletion stays off; telemetry label is now `2.1.1-mac`.
- **First-run download-source notice, Settings/About cleanup and the bundled static 3D render for Whale Island** as in 2.1.0.

#### Known limitations

- **True incremental updates (Sparkle 2) are not shipped yet**: builds are ad-hoc signed (`CODE_SIGN_IDENTITY = "-"`), there is no Developer ID certificate in the keychain, no signing/notarization secrets in the repository, and the DMG is not notarized. Without these, Sparkle 2 / EdDSA identity verification cannot be done safely, so 2.1.1 keeps SHA-256-verified full-DMG updates plus the self-hosted manifest; Sparkle 2 and real deltas wait for a Developer ID + notarization pipeline.
- **Upstream Agent Hive is not ported**: upstream 2.1.x Hive relies on the newer `agent-host` runtime `lib/hive/*` feed/room protocol and cross-device nodes; the bundled runtime here is still DSH `0.3.0-rc.1` (web profile) without Hive. No placeholder entry or fake feature is added.
- Live interactive 3D, a full multi-window/Inspector layout overhaul and some newer upstream features are roadmap items.

## 2.1.0 · 2026-12-19（已撤回 / withdrawn）

### 中文

**DSH Go Mac 2.1.0：面向 macOS 的独立桌面客户端。** 这一版把桌面效率、分发基础设施与品牌一致性补齐，并纳入此前内部测试版的全部修复（2.0.1 为内部测试构建，已撤回，不作为公开版本提供）。

#### 新功能

- **菜单栏 Agent + 快速任务（⌥Space）**：菜单栏状态项实时显示当前回合、耗时、待批准数量与主机；新增「快速任务」入口与全局快捷键 ⌥Space，唤起后可把一句话发送到当前会话，或新建对话发送并直接跳到进度页面。所有状态来自真实运行时会话，不读取剪贴板、屏幕或其他应用内容，不绕过任何审批。
- **自建下载镜像与正式更新清单**：新增 `https://dshgomac.lz-s.cn/download/<版本>/<文件>` 下载镜像与 `https://dshgomac.lz-s.cn/updates/latest.json` 更新清单，应用默认优先查询镜像清单与镜像下载，GitHub Release `update.json`、REST API 与既有加速器依次回退；所有下载仍校验 SHA-256。GitHub Releases 继续作为公开发布与备用渠道。
- **桌面统一安全区**：所有自绘顶栏页面（终端、会话搜索、输出、媒体/图片查看、Diff、Mermaid 预览、论坛、启动/壁纸编辑、Bot 详情、伙伴日志、Bot 对话等）统一使用 `dshPagePadding`，返回按钮与页面标题不再与红黄绿窗口按钮重叠；此前内部版的窗口拖动、双击缩放、⌘, 设置、居中玻璃弹层一并转正。
- **品牌统一**：鲸屿海报印章、截图/长图导出文件名、分享码文件名、分享导出 metadata、远端主机说明与系统权限提示统一为 **DSH Go Mac** / `dsh-go-mac`；上游 DSH Go 署名、AGPL 许可证、`dshgo://` 与 `.dshgo` 兼容格式保持不变。

#### 改进

- **DSH Insights 默认开启**：新安装与升级用户（此前未做过选择）自动加入，首次启动流程展示用途、数据类别与关闭/删除方式；明确关闭/拒绝或删除过数据的用户保持关闭，升级不会重新开启；关闭立即停止采集并清空本地队列。遥测标识升级为 `2.1.0-mac`，可与旧版本区分。
- **首次启动下载来源确认**：明确本项目是独立维护的第三方 macOS 客户端（非 DeepSeek 官方产品、非上游 Android 版），官方渠道仅为本仓库 GitHub Releases，并保留上游 DSH Go 原作者署名。
- **设置与关于页**：隐藏 Android 专属的后台保活/系统权限/本地 OCR 入口，提供 Mac 后台运行与系统权限说明；关于页区分 DSH Go Mac 项目、移植维护者与上游原作者；清理「点 Star 领取」及 30+ 处「手机」措辞（菜单栏、伙伴小屋、执行主机、工坊、分享卡、备份、语音等）。
- **鲸屿 3D 小屋**：macOS 暂未移植实时 WebView 场景，显示同主题 3D 渲染预览与说明，不再报「暂时打不开」。

#### 修复

- 修复手机式底部弹层在宽窗口中从底部升起的问题：macOS 宽窗口改为居中玻璃对话框（限宽限高、遮罩/Esc 关闭）。
- 修复聊天顶栏与侧栏/导航轨在 macOS 宽窗下错位 28px。
- 修复上游匿名统计在用户看到开关前即计数/发送的问题；Mac 版的上游统计保持暂停。
- 修复分享/导出仍使用旧品牌的问题（见「品牌统一」）。

#### 已知限制

- **真实增量更新（Sparkle 2）暂未上线**：项目当前为 ad-hoc 签名（`CODE_SIGN_IDENTITY = "-"`），本地钥匙串无 Developer ID 签名证书，仓库未配置签名/公证 secrets，安装包未经 Apple 公证。缺少这些条件时接入 Sparkle 2 / EdDSA 增量更新无法安全验证更新包身份，因此本版本继续使用 SHA-256 校验的完整 DMG 更新 + 自建更新清单；待具备 Developer ID 证书、Hardened Runtime 与公证流水线后再落地 Sparkle 2 与真实 delta。
- **上游 Agent Hive / 蜂巢未移植**：上游 2.1.x 的蜂巢依赖新版 `agent-host` 运行时的 `lib/hive/*` 流/房间协议与跨设备节点；本项目内置运行时仍为 DSH `0.3.0-rc.1`（web profile），不含 Hive 协议。本版本不添加占位入口或伪造功能，蜂巢留待同步运行时后再移植。
- 鲸屿实时 3D 交互场景、完整的多窗口/Inspector 布局重构与部分上游新功能（外部 Agent 默认启动项等）列入后续版本路线图。

### English

**DSH Go Mac 2.1.0 — a native desktop client for macOS.** This release completes the desktop workflow, self-hosted update infrastructure and brand consistency, and includes every fix from the internal 2.0.1 test build (2.0.1 was never an official release and has been withdrawn).

#### New

- **Menu-bar agent + Quick Task (⌥Space)**: the status item shows the real running turn, elapsed time, pending approvals and host. A Quick Task button and the global ⌥Space shortcut open a small launcher that sends a task to the current chat or creates a new chat and jumps straight to its progress. State comes from live runtime sessions; no clipboard, screen or other app content is read, and no approval is bypassed.
- **Self-hosted download mirror & official update feed**: `https://dshgomac.lz-s.cn/download/<version>/<file>` serves installers and `https://dshgomac.lz-s.cn/updates/latest.json` is the update manifest carrying the installer's SHA-256 and size. The app checks the mirror feed first, then GitHub `update.json`, REST API and existing accelerators as fallbacks; GitHub Releases remains the public publishing channel. Every download is SHA-256 verified.
- **Unified desktop safe area**: every custom-top-bar page (terminal, session search, output, media/image viewers, diff, Mermaid preview, forum, launch/wallpaper editors, Bot details, companion log, Bot chat, etc.) now uses `dshPagePadding`, so back buttons and titles never overlap the traffic lights. Window drag, double-click zoom, ⌘, Settings and centered glass sheets from the internal build are promoted.
- **Brand consistency**: Whale Island poster stamp, screenshot/long-image export filenames, share-code filenames, share metadata, remote-host copy and system permission prompts now say **DSH Go Mac** / `dsh-go-mac`; upstream DSH Go credit, AGPL license and `dshgo://` / `.dshgo` compatibility stay intact.

#### Improvements

- **DSH Insights on by default**: fresh installs and upgrades without a previous choice auto-enroll, with purpose, data categories and opt-out/delete shown in first-run; an explicit decline or deletion stays off across upgrades; turning it off stops collection and clears the queue immediately. Telemetry label is now `2.1.0-mac`.
- **First-run download-source notice** redesigned for the Mac client: independent third-party macOS client, not an official DeepSeek product or the upstream Android release; only this repository's GitHub Releases is the official channel, with upstream credit preserved.
- **Settings & About**: Android-only keep-alive/permissions/local OCR entries are hidden on Mac and replaced with Mac background/permission notes; About separates the port project, maintainer and upstream author; the stale “Star to claim” label and 30+ “phone” strings were cleaned up.
- **Whale Island 3D cabin**: the live WebView scene is not ported to macOS yet; the bundled themed 3D render is shown instead of an error.

#### Fixes

- Phone-style bottom sheets became centered glass dialogs in wide macOS windows.
- Chat header aligned with the sidebar/rail (28px mismatch fixed).
- Upstream anonymous usage stats no longer count or send before the notice is seen; upstream stats stay paused on Mac.
- Old-brand export/share strings fixed (see Brand consistency).

#### Known limitations

- **True incremental updates (Sparkle 2) are not shipped yet**: builds are ad-hoc signed (`CODE_SIGN_IDENTITY = "-"`), there is no Developer ID certificate in the keychain, no signing/notarization secrets in the repository, and the DMG is not notarized. Without these, Sparkle 2 / EdDSA identity verification cannot be done safely, so 2.1.0 keeps SHA-256-verified full-DMG updates plus the self-hosted manifest; Sparkle 2 and real deltas wait for a Developer ID + notarization pipeline.
- **Upstream Agent Hive is not ported**: upstream 2.1.x Hive relies on the newer `agent-host` runtime `lib/hive/*` feed/room protocol and cross-device nodes; the bundled runtime here is still DSH `0.3.0-rc.1` (web profile) without Hive. No placeholder entry or fake feature is added.
- Live interactive 3D, a full multi-window/Inspector layout overhaul and some newer upstream features (e.g. external-agent default startup) are roadmap items.

## 2.0.0 · 2026-12-15

### 中文

macOS 版同步上游 DSH Go `1.6.1 → 1.9.2`，内置引擎升级到 **DSH 0.3.0-rc.1**（Node.js 24.22.3，运行时 `macos-r8`），并把 Mac 操控换成 DeepSeek 官方的 **Computer Use**：配合 **DeepSeek-V4.1-Flash-1214** 的电脑操作能力，DSH 现在能真正看见并操作这台 Mac 上的应用。

#### 新功能

- **官方自动电脑操作替换 Peekaboo。** 移除旧的 Peekaboo MCP 桥接，改用 DSH 自带的 `@deepseek-ai/dsh-cua-macos`（`DSH Computer Use.app`）：读取辅助功能树和截图，在后台点击、输入、滚动、操作菜单。第一次操作某个应用会请求授权（本次允许 / 始终允许），也可以随时在设置里重置。设置 → **Mac 操控** 提供总开关、屏幕录制与辅助功能权限状态、一键申请。
- **适配 DeepSeek 新模型。** V4.1-Flash-1214 针对 computer use 做了训练；引擎 0.3 的并行工具调用与 CUA 工具接口让连续操作更快、更稳，长任务不容易在中途迷路。
- **上游 1.7–1.9 的全部能力。** 时间线与「时间脉络」（任务暂停/恢复、优先级、留言）；连接器与 MCP 全部在 App 内管理（添加、编辑、测试、重连、账号登录）；执行主机（本机 / SSH 远程）；可视化交互卡片与聊天内 HTML 小应用；全屏编辑、按住说话、8–32 对话字号、年度热力图；精简模式；双源插件市场与双列创意工坊；伙伴门廊（串门是手机之间的能力，Mac 上保留本地界面）；官方下载渠道提示。
- **升级与恢复更稳。** DSH 0.3 配置自动迁移、残留写锁接管、安全模式一键「停用第三方插件并重启」。

#### macOS 适配

- 运行时 `macos-r8`：DSH 0.3.0-rc.1 + Node 24.22.3，补丁链重新对齐；Computer Use helper 随包分发，安装时去掉隔离属性并校验签名。
- 手机专属入口（手机操控快车道、实时活动、Android 根目录 / SAF、语音模型下载）在 Mac 上隐藏；语音继续走系统 `SFSpeechRecognizer`。
- DMG 内仍是 `DSH Go Mac.app`，拖进「应用程序」可直接覆盖 1.5.x，数据与设置保留。

#### 修复

- 1.5.0 的 DMG 签名失效和应用名不一致（1.5.1 已修，2.0.0 保留）。
- 宽窗口下的标题栏拖拽、页面返回和聊天头部布局。
- macOS 的 SQLite 改用系统库，构建和测试不再依赖外网下载 dylib。

### English

The macOS port is synced with upstream DSH Go `1.6.1 → 1.9.2` and ships **DSH 0.3.0-rc.1** (Node.js 24.22.3, runtime `macos-r8`). Mac control is now DeepSeek's official **Computer Use**, which pairs with **DeepSeek-V4.1-Flash-1214** to actually see and operate apps on this Mac.

#### New Features

- **Official Computer Use replaces Peekaboo.** The old Peekaboo MCP bridge is gone. DSH now loads its own `@deepseek-ai/dsh-cua-macos` provider (`DSH Computer Use.app`): it reads the accessibility tree and screenshots, then clicks, types, scrolls and opens menus in the background. The first time it touches an app it asks for permission (once or always), and you can reset access later. **Settings → Mac control** has the master switch, Screen Recording and Accessibility status, and one-tap permission requests.
- **Built for DeepSeek's new model.** V4.1-Flash-1214 is trained for computer use; DSH 0.3's parallel tool calls and CUA tool surface make long chains faster and steadier.
- **Everything upstream shipped in 1.7–1.9.** Timeline and Activity Stream (pause/resume tasks, priority, notes); Connectors & MCP managed entirely in the app (add, edit, test, reconnect, sign in); execution hosts (local or SSH); visual reply cards and in-chat HTML mini-apps; full-screen composer, push-to-talk, 8–32 chat font size, yearly heatmap; Slim Mode; dual-source Plugin Market and the 2-column Creative Workshop; Companion Porch (visits are phone-to-phone, so the Mac keeps the local UI only); official download-channel notice.
- **Safer upgrades and recovery.** DSH 0.3 config migration, stale writer-lock takeover, and one-tap **Disable third-party plugins and restart** in safe mode.

#### macOS Adaptations

- Runtime `macos-r8`: DSH 0.3.0-rc.1 + Node 24.22.3 with a rebased patch chain. The Computer Use helper ships inside the runtime; installation strips quarantine and verifies its signature.
- Phone-only entry points (phone-control fast lane, Live Activities, Android root/SAF, voice model downloads) are hidden on the Mac; speech keeps using `SFSpeechRecognizer`.
- The DMG still contains `DSH Go Mac.app`, so dragging it into Applications replaces 1.5.x and keeps your data and settings.

#### Fixes

- The broken signature and mismatched app name from the 1.5.0 DMG (fixed in 1.5.1 and kept here).
- Title-bar dragging, page back, and chat-header layout in wide windows.
- macOS now uses the system SQLite library, so builds and tests no longer download a dylib from the network.

### 中文

#### 修复

- **DMG 安装包「已损坏」。** 1.5.0 在 Xcode 签名之后才把 Peekaboo 放进 App 的 Resources，原签名因此失效；下载后 Gatekeeper 会报「dsh_go 已损坏，无法打开」。1.5.1 在打包前重新做一次 ad-hoc 签名并校验，右键 →「打开」即可正常运行。
- **安装包里的应用名。** DMG 里改为 `DSH Go Mac.app`，拖进「应用程序」会直接覆盖旧版本，不再并排出现一个 `dsh_go.app`。可执行文件与 Bundle ID 不变，原有数据、设置和对话都保留。

#### 说明

- 1.5.0 已经装出的 `/Applications/dsh_go.app` 可以删除；新版会落在 `DSH Go Mac.app`。
- 仍未签名/公证；首次打开需要右键 →「打开」，或 `xattr -dr com.apple.quarantine "/Applications/DSH Go Mac.app"`。

### English

#### Fixes

- **“dsh_go is damaged” from the 1.5.0 DMG.** Peekaboo was copied into the app's Resources after Xcode had signed it, invalidating the signature, so Gatekeeper reported the app as damaged. 1.5.1 re-signs the bundle ad-hoc before packaging and verifies it; right-click → Open works.
- **The app's name in the disk image.** The DMG now contains `DSH Go Mac.app`, so dragging it into Applications replaces the old install instead of adding a second `dsh_go.app`. The executable and bundle identifier are unchanged; conversations, settings and data are kept.

#### Notes

- An existing `/Applications/dsh_go.app` from 1.5.0 can be deleted; the new build installs as `DSH Go Mac.app`.
- The build is still unsigned and not notarized; on first open use right-click → Open, or `xattr -dr com.apple.quarantine "/Applications/DSH Go Mac.app"`.

## 1.5.1 · 2026-12-04

### 中文

修复 1.5.0 的安装包问题：DMG 里的应用改回显示名 **DSH Go Mac.app**，拖进「应用程序」会直接覆盖旧版本；Peekaboo helper 在签名后复制导致签名失效的问题修复，不再提示「已损坏」。

### English

Fixes the 1.5.0 package: the DMG now contains **DSH Go Mac.app**, so dragging it into Applications replaces the old install, and the Peekaboo helper no longer invalidates the signature after signing ("is damaged" is gone).

## 1.5.0 · 2026-12-03

### 中文

macOS 版一次性同步上游 DSH Go 1.0.16 → 1.6.1 的全部客户端能力，内置运行时升级到 `macos-r7`（DSH 0.2.2-rc.1，补丁链与上游 1.6.1 对齐，269 个补丁里取 Android 同源的 229 个）。

#### 新功能

- **语音通话**：顶栏新增通话键，支持随时打断、实时字幕、可调结束停顿；macOS 使用系统 `SFSpeechRecognizer`，不需要下载识别模型。
- **长按选字**：长按消息直接选中按到的词，可拖动两端跨屏选择，支持复制、引用、分享、朗读、全选；自己发的消息也能引用。
- **远程主机**：对话可加密备份到本机并恢复到原主机或另一台主机；主机支持时可在 App 内直接打开 DSH 网页版。
- **酒馆**：支持酒馆助手脚本库、原生 MVU 变量、DeepSeek 网页对话导入、大卡加速、上下文整段裁剪和省电渲染。
- **让 AI 做一只宠物**：带上 GIF、逐帧图或 Aseprite 素材即可生成宠物包。
- **会话搜索**：可以搜到自己问过的话和回复摘要，中文词中间也能命中。
- **手机操控确认三档**：允许一次、本轮允许、取消，可维护「始终允许」名单。
- **伙伴小屋完整模式**：伙伴可以在自己的 DSH 会话里工作，支持多个伙伴、通话和主会话入口。
- **右侧栏信息页重做**：标题、用时、步骤、改动文件、tokens/秒、上下文占用可直接查看和修改；带后台任务页签。
- **工作区 PR 追踪**：信息页显示 PR 编号、CI 与评审结论，点开可在 GitHub 打开，公开仓库免登录。
- **插件市场风险提示**与首次进入确认。
- **声音与触感**：发送、完成、审批、提问、出错等各有节奏与提示音；macOS 无触感硬件，声音按系统能力降级。
- **小鲸鱼启动动画**：约 4 秒，可轻点跳过；开启「减少动画」时显示静态图标。
- **满月纪念卡**：更新后弹出一次。
- **视频壁纸**：macOS 暂以首帧静态显示（原生播放器尚未移植），图片与动态帧壁纸正常。
- **分享长图**、**超长工具输出折叠**、**从本地导入插件包**等上游能力一并合入。

#### 改进

- 长回复分块渲染，流式输出只重排最后一块；内存紧张时释放头像静帧缓存。
- 跨屏选字、玻璃质感选区与手柄。
- 远程主机后台连接与状态显示分离：主机连接、会话同步、实际线路各就各位。
- 更新检查会在启动和回到前台时进行（24 小时内不重复），下载完成的包在检查失败后仍可安装。
- OpenAI 订阅渠道按模型能力接收图片。
- 内置运行时改为上游 1.6.1 的完整补丁链，启动、会话持久化、附件、媒体与插件行为与上游一致。

#### 修复

- 排队消息「立即发送」会等主机真正空闲；权限面板默认值恢复正确。
- 桌宠自定义大小和位置冷启动后保留。
- 看屏吐槽记录归属正确，悬浮聊天历史晚到不会冲掉刚发的话。
- 侧栏 PR 行认对分支，检查默认只列失败项。
- 升级到 1.1.0 后本机新建对话失败、会话列表超过 8 MB 加载失败、DNS 首台拒绝导致联网失败、插件 API Key 无法输入等上游修复全部合入。
- macOS 保留原生窗口、菜单栏、系统通知审批、官方 DSH 直连、手机 SSH 接管、Peekaboo Mac 操控与 DMG 应用内更新。

#### 验证情况

Flutter 静态分析与 macOS 单元测试通过；运行时补丁链在本机构建校验。DMG 由 GitHub Actions 在 tag 上构建，尚未在真机逐项走查。macOS 上不提供的功能（实时活动、Android 手机操控、Android Shell、tawcroot、视频壁纸原生播放）会在界面中隐藏或降级。

### English

The macOS port catches up with every upstream DSH Go release from 1.0.16 through 1.6.1 in one step. The bundled runtime moves to `macos-r7` (DSH 0.2.2-rc.1, patch chain aligned with upstream 1.6.1: the 229 Android-shared patches out of 269).

#### New

- **Voice calls** from the header, with interruption, live captions and an adjustable end-of-speech pause; macOS uses the system `SFSpeechRecognizer`, so no model download is needed.
- **Long-press selection** across a scrolling reply, with copy, quote, share, read-aloud and select-all; your own messages can be quoted too.
- **Remote hosts**: encrypted chat backup and restore to the same or another host, and the host's DSH web app inside the app when supported.
- **Tavern**: Tavern Helper scripts, native MVU variables, DeepSeek web chat import, faster large cards, whole-block context trimming and power-saving rendering.
- **Have the AI make a pet** from GIFs, frame sequences or Aseprite exports.
- **Chat search** finds your own questions and reply summaries, including Chinese words mid-sentence.
- **Three-way phone-control confirmation**: allow once, allow for this turn, or cancel, with an always-allowed list.
- **Companion room full mode**: your companion works in her own DSH session, with multiple companions, calls and a main-session entry.
- **Redesigned Info panel**: title, time, steps, changed files, tokens/sec and context use, editable where it makes sense, plus a Background tab.
- **Workspace PR tracking** with checks, review and merge state, opening on GitHub; public repositories need no sign-in.
- **Plugin-market risk notice** on first entry.
- **Sound and haptics** for sends, completions, approvals, questions and errors; macOS has no haptic hardware and degrades to sound.
- **Whale launch animation**, skippable, with a still icon under Reduce Motion.
- **One-month card**, shown once after updating.
- **Video wallpapers** currently show their first frame on macOS (the native player is not ported yet); image and frame wallpapers work.
- **Long share images**, **collapsible very long tool output**, **local plugin packages** and other upstream features are included.

#### Improvements

- Long replies render in blocks, only the last block relayouts while streaming, and bot avatar stills are released under memory pressure.
- Cross-screen selection with glassy selection handles.
- Remote host status split into host link, session sync and the actual route.
- Update checks run at launch and on returning to the app (at most once per 24 hours); a downloaded package stays installable after a failed check.
- OpenAI subscription models take images according to their declared capabilities.
- The bundled runtime now uses upstream 1.6.1's full patch chain, so startup, session persistence, attachments, media and plugins behave as upstream.

#### Fixes

- Send-now on a queued message waits for the host to be idle; permission defaults are right again.
- Custom pet size and position survive a cold start.
- Screen comments land in the right conversation, and late history no longer wipes a just-sent message.
- The side panel's PR row picks the right branch and lists only failing checks by default.
- Upstream fixes for local chats failing after 1.1.0, chat lists over 8 MB, the first DNS server refusing, and API keys not entering in plugin settings are all in.
- macOS keeps its native window, menu bar, notification approvals, official DSH link, phone SSH takeover, Peekaboo Mac control and in-app DMG update.

#### Testing

Flutter analysis and the macOS unit tests pass; the runtime patch chain is verified by a local build. The DMG is built by GitHub Actions on the tag and has not been walked through on a real device. Features macOS does not have (Live Activities, Android phone control, Android Shell, tawcroot, native video wallpaper) are hidden or degraded in the UI.

## 1.0.23 · 2026-11-13

### 中文

- 同步上游 DSH Go 1.0.16，内置运行时升级到 macos-r6。
- 上游新增酒馆角色扮演、创意工坊、悬浮伙伴、长工具输出折叠、tawcroot 实验启动等能力；Mac 端沿用原生窗口、菜单栏和本地/远程主机。
- Mac 操控继续使用 Peekaboo 4.9.8：macOS 15+ 可在「设置 › Mac 操控」开启，macOS 12–14 显示未就绪。
- macOS 应用内更新继续支持下载 DMG、校验后直接打开安装包。
- 对话、插件和设置保留；运行时升级会替换 App 管理的引擎部分。

### English

- Synced with upstream DSH Go 1.0.16 and moved the bundled runtime to macos-r6.
- Upstream adds the tavern role-play mode, workshop, floating companion, collapsible long tool output, and experimental tawcroot launch; the Mac port keeps its native window, menu bar, and local/remote host flows.
- Mac control remains on Peekaboo 4.9.8: macOS 15+ can enable it from Settings › Mac Control; macOS 12–14 shows it as not ready.
- In-app updates on macOS still download, verify, and open the DMG directly.
- Conversations, plugins and settings are kept; the runtime upgrade replaces the App-managed engine parts.

## 1.0.21 · 2026-11-08

### 中文

- 同步上游 DSH Go 1.0.12，内置运行时升级到 macos-r5。
- 新增 Mac 操控：集成 Peekaboo 4.9.8；macOS 15+ 可在「设置 › Mac 操控」开启，macOS 12–14 显示未就绪。
- Mac 操控以后台方式提供截图、辅助功能元素、点击、输入、滚动、窗口和菜单工具；不开放 Shell、浏览器、对话框和剪贴板，不逐次确认。
- 修复 macOS 应用内更新：下载 DMG、校验后直接打开安装包。
- 权限引导覆盖屏幕录制、辅助功能和事件合成，系统里显示的授权对象是 dsh_go。

### English

- Synced with upstream DSH Go 1.0.12 and moved the bundled runtime to macos-r5.
- Added Mac control with Peekaboo 4.9.8. macOS 15+ can enable it from Settings › Mac Control; macOS 12–14 shows it as not ready.
- Mac control provides background screen capture, accessibility elements, click, type, scroll, window and menu tools. Shell, browser, dialogs and the clipboard remain closed, and actions are not confirmed one by one.
- Fixed in-app updates on macOS: the DMG is downloaded, verified, and opened directly.
- Permission guidance covers Screen Recording, Accessibility and Event Synthesizing; macOS shows the grant under dsh_go.

# 更新日志 · Changelog

## 1.0.20 · 2026-11-06

### 中文

- 内置引擎升级到 DSH 0.2.2-rc.1，同步上游 DSH Go 1.0.11。
- 升级会替换内置运行时；对话、插件和设置保留，运行时里手动安装的依赖需要重装。
- 调度任务改用新规则；旧版引擎不能读回新建的定时任务。
- 同步手机版 Web 抽屉与设置页、灵动动效、插件槽位，以及分享、远程、更新和语音修复。
- macOS 原生窗口、菜单栏和系统通知审批不变。

### English

- The bundled engine is now DSH 0.2.2-rc.1, synced with upstream DSH Go 1.0.11.
- Upgrading replaces the bundled runtime; conversations, plugins and settings are kept, while packages installed inside the runtime need to be reinstalled.
- Scheduled tasks use the new rule format; the old engine cannot read tasks created with it.
- Includes the phone web drawer and settings, fluid motion, plugin slots, plus sharing, remote, update and voice fixes from upstream.
- The native macOS window, menu bar and notification approvals are unchanged.

## 1.0.19 · 2026-11-04

### 中文

- 同步上游 DSH Go 1.0.10：远程主机详情与工作区上传、动效细节、模型默认值与定时授权补丁、PRoot 临时文件清理。
- macOS 版保留原生窗口、菜单栏、系统通知审批和本地/远程主机流程；设置页补充原作者信息与移植署名。

### English

- Synced with upstream DSH Go 1.0.10: host details and workspace uploads, motion polish, model-default and schedule-authorization patches, and PRoot temp-file cleanup.
- The macOS build keeps its native window, menu bar, notification approvals, and local/remote host flows; About now credits both the upstream author and the Mac port.

每个版本先中文、后英文。发版时把对应版本的正文（不含版本标题）作为 Release 正文，见 `docs/release.md`。

## 1.0.4 · 2026-10-31

### 中文

- 正式下载统一为 arm64 安装包，发布页明确标出安装包和辅助更新文件的用途。
- DSH Remote 默认自动选择连接方式，优先尝试局域网 / P2P，再尝试 TURN，最后回落 Relay。升级后不再需要打开直连开关，旧的关闭设置也会迁移到自动策略；相应路径需服务端与主机支持。
- 新增网络详情：点击连接卡或主机旁的网络标签，查看实际路径、连接耗时、可测的往返延迟及回落原因。重连后清除旧测量，改善 Wi-Fi 与蜂窝网络切换时的连接恢复。
- 官方插件市场已上架「生图生视频」，支持在当前主机上生成图片和视频。可从「设置 → 插件 → 插件市场 → 官方」安装；主机尚未安装时，「设置 → 图像与视频」也有安装入口。插件需单独安装并配置服务商。

### English

- Public downloads now provide one arm64 installer, with release-page guidance distinguishing it from update and verification files.
- DSH Remote now selects its connection automatically, trying LAN / P2P first, then TURN, and finally Relay. Upgrading also migrates the old disabled-direct setting to the automatic policy. Compatible server and Host support is required for each path.
- Added network details. Tap the route label on the connection card or beside a Host to see the actual route, connection time, available round-trip latency and fallback reason. Old measurements are cleared after reconnects, with improved recovery when switching between Wi-Fi and cellular networks.
- The official plugin market now includes Images and video for generation on the selected Host. Install it from Settings → Plugins → Plugin market → Official, or from Settings → Images and video when it is missing. The plugin remains a separate install and requires provider configuration.

## 1.0.3 · 2026-10-31

### 中文

- 修复更换桌面图标后出现两个入口的问题：保留正在使用的页面，回到桌面后完成切换；连续更换、强停后重开和刚切换就重启也能恢复最后选择。
- 手机操控新增无障碍自动恢复设置。授予系统设置权限后，手机操控开启期间会尝试恢复被关闭或断开的服务，并保留其他无障碍服务。Android 强制停止 App 后仍需手动重新打开。
- 桌宠新增「问一句」和新会话入口，可直接在气泡里处理支持的工具审批与简单问题；语音识别结果先回填草稿，由你确认发送。修复无障碍浮窗异常时的窗口创建、频繁重试，以及键盘遮挡输入栏的问题。
- DSH Remote 新增可选 P2P 直连和 TURN 配置，默认关闭；直连不可用时回退中继。需服务端与主机支持相应协议。
- 插件市场支持官方目录、固定版本更新、风险说明和分享链接，媒体生成设置也可跳转到对应插件。插件仍需单独安装，未上架的插件不会显示为可安装。

### English

- Fixed duplicate launcher entries after changing the app icon. The current page stays open, and the switch finishes when you return home. Rapid changes, relaunches after force-stop, and reboots immediately after a change retain the saved choice.
- Added optional accessibility recovery for Phone Control. After granting secure-settings access, the app can restore a disabled or disconnected service while Phone Control is enabled, preserving other accessibility services. Android force-stop still requires reopening the app.
- Added quick asks and new chats from the floating pet, supported approval and simple-question actions in bubbles, and voice input that fills a draft for explicit sending. Fixed accessibility-overlay window creation, excessive retries after a window failure, and the keyboard covering the input bar.
- Added opt-in P2P and TURN configuration for DSH Remote, off by default, with Relay fallback when direct connection is unavailable. Compatible server and Host support is required.
- The plugin market now supports an official catalog, pinned-version updates, risk notices and share links. Media generation settings link to the relevant plugin. Plugins remain separate installs; unpublished packages are not offered as installable.

## 1.0.2 · 2026-10-30

### 中文

- DSH Remote 更省流量：会话列表不再在每次对话状态变化时整份重新下载；App 切到后台 30 秒后，进行中的对话暂停逐字推送，回到前台时一次同步到最新（会短暂显示同步中）；连接有数据往来时不再额外发送检测请求，网络慢时也不容易误判断线、反复重连。
- DSH Remote 跟进 ds-harness-remote 的最新协议：主机插件更新到 0.6.0 后，远程流量会改走服务器分配的独立中继节点，减轻主服务器的压力；协议校验也和上游保持一致。感谢 DSH Remote 作者李国宝。

### English

- DSH Remote uses less data: the session list is no longer downloaded in full every time a chat changes state; 30 seconds after DSH Go goes to the background, a running chat stops streaming word by word and catches up in one go when you return (it shows syncing briefly); and the connection no longer sends extra health checks while data is flowing, so a slow network is less likely to look like a drop and reconnect over and over.
- DSH Remote follows the latest ds-harness-remote protocol: once the Host plugin is on 0.6.0, remote traffic moves to a separate Relay node assigned by the server, taking load off the main server; protocol checks match upstream too. Thanks to liguobao, the author of DSH Remote.

## 1.0.1 · 2026-10-30

### 中文

- 高刷新率：在支持 90Hz、120Hz 的手机上，DSH Go 会用屏幕最高的刷新率运行。之前部分系统（例如 OriginOS、HyperOS、ColorOS）会把它限制在 60Hz 或 90Hz。系统设置里选的刷新率和省电模式仍然优先。
- 安装包同时带 v1、v2、v3 三种签名，只认旧式签名的安装器和安全检测也能正常安装。签名证书没有变，可以直接覆盖 1.0.0 升级，对话和设置都会保留。
- 应用内更新的弹窗里多了一个「去 Star」按钮，可以顺手去 GitHub 给项目点个 Star。
- GitHub 发布页只放常见手机用的 arm64 安装包；模拟器和 x86 设备用的版本在发布说明末尾的「其他版本下载」里。

### English

- High refresh rate: on 90 Hz and 120 Hz phones, DSH Go now runs at the screen's highest refresh rate. Some systems (OriginOS, HyperOS and ColorOS, for example) used to hold it at 60 or 90 Hz. The refresh rate you choose in system settings and power saving still come first.
- The APK now carries v1, v2 and v3 signatures, so installers and security checks that only read the older signature accept it too. The signing certificate hasn't changed: it installs over 1.0.0 and keeps your chats and settings.
- The in-app update sheet has a Star it button for a quick star on GitHub.
- The GitHub release page offers the arm64 APK for most phones; the build for emulators and x86 devices is under "Other builds" at the end of the release notes.

## 1.0.0 · 2026-10-30

### 中文

DSH Go 1.0.0 来了，这是第一个公开版本。它让你在 Android 手机上运行 DeepSeek Harness（DSH），也能连上电脑或服务器上的 DSH，走到哪儿都能接着聊、接着干活。DSH Go 以 AGPL-3.0 开源，欢迎来 GitHub 看看。感谢测试期间每一位反馈问题、提出建议的朋友；已经在用 0.9.10 的，这一版功能不变，只是正式换上 1.0.0 的版本号。

现在的 DSH Go 可以：

- **本机运行**：在 App 里装好 Ubuntu、Node.js 和 DSH 运行环境，不用 Root，也不用另装 Termux。
- **远程主机**：通过 SSH 或 DSH Remote 使用电脑、服务器上的 DSH；只连远程时，手机上不必安装运行环境。
- **对话**：切换模型、发图片，回复中途也能插话；工具审批和提问在对话里直接处理，原生界面和网页版一键切换。
- **插件**：从插件市场安装；适配 DSH Go 的插件以原生的工具卡、表单和面板呈现，设置页也是原生的。仓库附带 SDK、教程和示例。
- **手机操控**：开启权限后，让本机引擎看屏幕、点按和输入，随时可以暂停或停止。确认方式可选「关键步骤先问我」或「全程自动」；可选的「解除限制」默认全部关闭，开启前会先说明风险。Android 14 及以上还能用不打扰模式，在看不见的屏幕上操作，不耽误你用手机。
- **离线语音输入**：语音模型（约 241 MB）下载到手机上，在本地识别。
- **宠物**：Deepy 小鲸鱼和鲸娘陪你干活，打开「App 外显示」还能跟你到桌面。
- **分享**：把一条回复、选中的消息或整段对话分享成链接、图片、文件或文字；链接端到端加密，对方可以在浏览器里回放，或在 DSH Go 里接着聊。
- **外观**：六套配色，也可以跟随壁纸或自选颜色；换桌面图标，用自己的壁纸和启动画面；界面支持中文和英文。
- **匿名使用统计**：只发送每天的使用次数和 App、系统版本等基本信息，不含对话、文件和账号；默认开启，在 设置 › 隐私与分享 随时关闭。
- **图像与视频生成即将上线**：App 这边已经就绪，生成插件发布后即可在对话里使用。

此前 0.9.x 各版本的详细改动见[更新日志](https://github.com/ccch1mneyyy/dsh-go/blob/HEAD/docs/changelog.md)。

### English

DSH Go 1.0.0 is here, our first public release. It runs DeepSeek Harness (DSH) on your Android phone or connects to DSH on your computer or server, so you can pick up a chat or a task wherever you are. DSH Go is open source under AGPL-3.0; come take a look on GitHub. Thank you to everyone who reported problems and shared ideas during testing. If you're already on 0.9.10, nothing changes but the version number: it's the same app, now 1.0.0.

What DSH Go does today:

- **On your phone:** install the Ubuntu, Node.js and DSH runtime from the app, without Root or a separate Termux.
- **Remote hosts:** use DSH on a computer or server over SSH or DSH Remote; if you only connect remotely, the phone doesn't need the runtime.
- **Chat:** switch models, send images and step in while a reply is still coming; handle tool approvals and questions right in the chat, and switch between the native and web interfaces in one tap.
- **Plugins:** install from the plugin market; plugins adapted for DSH Go show up as native tool cards, forms and panels, with native settings pages too. The repository includes an SDK, guides and examples.
- **Phone control:** once you grant the permissions, the local engine can read the screen, tap and type, and you can pause or stop it at any time. Choose "Ask me at key steps" or "Fully automatic"; the optional Lift limits switches are all off by default and explain the risks before they turn on. On Android 14 and later, non-disruptive mode works on a hidden screen while you keep using your phone.
- **Offline voice input:** the voice model (about 241 MB) downloads to the phone and recognises speech on the device.
- **Pets:** Deepy and Whale girl keep you company while DSH works, and with "Show outside the app" they come along to the home screen.
- **Sharing:** share one reply, selected messages or a whole chat as a link, an image, a file or text. Links are end-to-end encrypted, and the recipient can replay the chat in a browser or continue it in DSH Go.
- **Appearance:** six colour palettes, or follow your wallpaper or pick your own colour; change the app icon and use your own wallpaper and launch screen. The app is available in Chinese and English.
- **Anonymous usage stats:** only daily usage counts and basics like the app and Android version, never chats, files or accounts. On by default; turn it off any time in Settings › Privacy and sharing.
- **Image and video generation is on its way:** the app side is ready, and it opens up in chats once the generation plugin is released.

For the detailed history of the 0.9.x releases, see the [changelog](https://github.com/ccch1mneyyy/dsh-go/blob/HEAD/docs/changelog.md).

## 0.9.10 · 2026-10-30

### 中文

- 手机操控：不打扰模式下输入文字，总是写进 AI 指定的那个输入框，并整体替换原来的内容；页面上有密码或验证码输入框、或者页面没能读全时，只给文字不附截图；英文界面的验证码、口令输入框也能认出来。「关键步骤先问我」在英文界面的发送、删除、付款、购买等按钮前也会先确认。
- 停止引擎时，正在进行的手机操作一起停下，排在后面的也不再执行。
- 语音模型下载完成后，已经打开的对话里马上出现麦克风，不用退出重进。
- 登录 DSH Remote：取消后不会再打开浏览器，也不会过一会儿变成已登录；退出登录后，各登录方式的按钮照常显示。
- 自己的启动动图：最后一帧按原本的时长显示完再进入 App，不再一闪而过。
- 选文件时超过大小或数量上限会马上提示，不再先把整个文件读完。
- 连接远程主机时，对话里图片的缩略图和预览同时下载，预览不再报读取失败。
- 应用内更新：下载时手机存储满了，会提示存储可能已满、清理后重试，不再一直卡在下载中。
- 首次安装后第一次运行期间导入的配置，不会被安全模式的「恢复上次正常的配置」当成正常配置。
- 使用说明：插件设置显示「未保存」时要点底部「保存」并等到「已生效」；DSH Remote 登录选和主机上相同的登录方式；停止分享后，4 秒撤销期过去、删除成功时链接才失效。

### English

- Phone control: in non-disruptive mode, typing always goes into the field AI asked for and replaces what was there. A page with a password or code field, or one that couldn't be read in full, comes back as text only, without a screenshot, and English code and passcode fields are recognised too. "Ask me at key steps" also asks before Send, Delete, Pay, Buy and similar buttons in English apps.
- Stopping the engine also stops the phone action in progress, and the ones queued behind it no longer run.
- When the voice model finishes downloading, the microphone appears in a chat that's already open, without leaving and coming back.
- Signing in to DSH Remote: after you cancel, the browser no longer opens later and you don't end up signed in anyway; after signing out, each provider's button shows again.
- Your own launch animation holds its last frame for its full time before the app takes over, instead of flashing past.
- Picking files stops at the size and count limits right away, instead of reading the whole file first.
- On a remote host, an image's thumbnail and its preview can download at the same time without the preview failing to load.
- In-app updates: running out of storage during the download now says storage may be full, so you can free up space and retry, instead of waiting forever.
- A config imported during the very first run after install is no longer taken as the last working configuration by Safe mode's "Restore the last working configuration".
- User guide: when plugin settings show Unsaved, tap Save at the bottom and wait for Applied; DSH Remote sign-in uses the same provider as on the host; after Stop sharing, the link stops working once it's deleted after the 4 s Undo window.

## 0.9.9 · 2026-10-30

### 中文

- 手机操控可以全程自动：首次启动选「手机操控」时，可以选「关键步骤先问我」或「全程自动」，之后在 设置 › 手机操控 › 确认方式 随时改，那里也列出了哪些事仍由你来操作。
- 解除限制（可选）：设置 › 手机操控 › 解除限制 有三个开关——系统设置、密码和验证码、DSH Go 自身，默认全部关闭。打开前会说明 AI 能做什么、可能出什么问题以及免责声明，需要按住「我了解风险，开启」约 1.5 秒，后果由你自行承担；任务进行中不能打开，关闭只要点一下。开着时悬浮条和手机操控页显示「已解除限制」。AI 输入的密码和验证码在操作记录、悬浮条和确认卡里只显示为 ••••，也不会出现在返回给模型的结果里。
- 自定义壁纸：设置 › 主题 › 壁纸 可以把自己的图片铺在首页、对话和抽屉后面，可以调模糊，浅色模式下提亮、深色模式下压暗；文字和背景的对比度始终保持在 4.5:1 以上。
- 启动画面：自己的启动画面不再限制 3 秒，图片和动图 8 MB 以内、视频 30 MB 以内，冷启动时完整播放，点一下就能跳过。换了桌面图标后，启动时只会出现你选的那个图标，不会先闪一下默认的蓝色图标。
- 直接启动本机引擎（设置 › 诊断 › 开发者选项）仍是实验功能，默认关闭。打开后，从旧版本升级的会先把插件文件整理一次，手机空间不够时先用兼容启动；某台手机上直接启动起不来（例如 Android 16 会拦截）时，会自动改用兼容启动，不进安全模式，也不会反复重试。
- 插件更新后提示重启引擎：正在运行的引擎要重启才会用上新版本，更新完成后直接给出重启的选项（连接远程主机时提示到那台电脑上重启）。
- 匿名使用统计：每天的使用次数（发消息、语音输入、手机操控、生成、分享各几次，装了几个插件），连同 App 和系统版本、CPU 架构、手机品牌（不含型号）、界面语言和本机引擎的启动方式，当天过后匿名发送一次；设备之间只用一个每 90 天更换的随机编号区分，不含对话、文件和账号。首次启动的欢迎页上就有开关，之后在 设置 › 隐私与分享 一键关闭，关闭后本机记下的次数和编号立即删除。从旧版本升级的会在首页提示一次。
- App 外的桌宠：拿起来、开心、醒来和打字时不再被裁掉；气泡放在桌宠画面的上方，不挡住动画，换动作时平滑跟着移动。
- 归档对话和卸载插件先等 4 秒，期间点「撤销」就原样保留，归档时进行中的一轮也不会停；切出 App 或接着归档、卸载别的时会立即执行。
- 陪你满半小时后，鲸娘会请你去 GitHub 给 DSH Go 点个 Star：一键打开仓库，点「已经点过啦」就不再出现；选「下次再说」的，累计再用 5 小时会再问一次，最多两次。只在首页或对话里、没有其他弹窗、当前对话也没有进行中的任务时出现。
- 远程主机登录 DSH Remote：服务器提供的每种登录方式都有自己的按钮，GitHub 排在最前（感谢 @HuanLinOTO）。
- 以前把新对话的默认权限设成「Auto」的，升级后本机引擎会清掉这个已失效的设置并重启一次，「本对话」和设置里的权限选项恢复正常。
- 其他：对话里 DSH 自己写进收件箱的提示不再显示成你发的消息；插件市场连不上时显示网络错误和重试，不再说「目录格式有误」；首次启动选了「桌宠与悬浮窗」而还没选桌宠时，会顺带选好默认桌宠；换了主机后，删除文件夹的「撤销」和批量置顶不会落到另一台主机上；语音「重新下载」时旧模型保留到新模型下载完；首次启动总结页的「继续」失败后可以再试；远程主机页的服务说明改为「服务由 liguobao/ds-harness-remote 提供」，点项目名可以打开它。

### English

- Phone control can run fully automatic: when you pick Phone control on first run, choose "Ask me at key steps" or "Fully automatic"; change it any time in Settings › Phone control › Confirmation, which also lists what still stays with you.
- Lift limits (optional): Settings › Phone control › Lift limits has three switches — system settings, passwords and codes, and DSH Go itself — all off by default. Turning one on first shows what AI can then do, what can go wrong and the disclaimer, and takes holding "I understand the risks, turn on" for about 1.5 s; you bear the risk. It can't be turned on while a task runs, and one tap turns it off. While any is on, the floating bar and the Phone control page say "Limits lifted". Passwords and codes AI types show only as •••• in the action log, the floating bar and confirmation cards, and never come back in the results sent to the model.
- Your own wallpaper: Settings › Theme › Wallpaper puts a picture of yours behind home, chats and the drawer, with Blur, plus Lighten in light mode and Dim in dark mode; text always keeps a contrast of 4.5:1 or more.
- Launch screen: your own launch screen is no longer capped at 3 s. Pictures and animations up to 8 MB and videos up to 30 MB play in full on a cold start, and a tap skips. After you change the app icon, launch only ever shows the icon you chose, never a flash of the default blue one first.
- Direct local engine launch (Settings › Diagnostics › Developer options) stays experimental and off by default. Turned on, an install upgraded from an earlier version first tidies its plugin files once, using compatible launch while the phone is short of space; on a phone where a direct start fails (Android 16 blocks it, for one), the app goes back to compatible launch on its own, without Safe mode or repeated retries.
- Plugin updates ask for an engine restart: the running engine keeps the old version until it restarts, so finishing an update offers the restart right there (on a remote host, it tells you to restart DSH on that computer).
- Anonymous usage stats: each day's counts (messages, voice inputs, phone control tasks, generations and shares, and installed plugins), with the app and Android version, CPU architecture, phone maker (not the model), app language and how the local engine started, go out anonymously once after the day ends. Devices are told apart only by a random ID that changes every 90 days; never chats, files or accounts. The switch is on the welcome screen on first run, and one tap in Settings › Privacy and sharing turns it off and deletes the counts and the ID on the phone at once. Installs updated from an earlier version are told once on the home screen.
- Pet outside the app: picked up, happy, waking or typing, it's no longer cut off; its bubble sits above the pet's picture instead of over it and glides along when the pose changes.
- Archiving a chat or uninstalling a plugin waits 4 s first: Undo keeps it as it was, a running turn included. Leaving the app, or archiving or uninstalling something else, carries it out at once.
- After half an hour together, the whale asks you to give DSH Go a Star on GitHub: one tap opens the repository, "Already starred" ends it for good, and "Maybe later" asks once more after another 5 hours of use — twice at most. It only appears on the home screen or in a chat, with no other dialog open and no task running in the current chat.
- Signing in to DSH Remote on the remote host page: each sign-in method the server offers gets its own button, GitHub first (thanks @HuanLinOTO).
- If the default permission for new chats was once set to Auto, the local engine clears that no-longer-valid setting after the update and restarts once, so the permission options in This chat and Settings load again.
- Other fixes: notes DSH writes into the inbox itself no longer look like your messages; when the plugin market can't connect it shows a network error with Retry instead of "Invalid directory format"; picking Pet over other apps on first run also picks the default pet if none was chosen; after switching hosts, a deleted folder's Undo and bulk pinning never land on the other host; Re-download in Voice input keeps the old model until the new one is in; a failed Continue on the first-run summary can be tried again; the remote host page now credits liguobao/ds-harness-remote, and tapping the project name opens it.

## 0.9.8 · 2026-10-29

### 中文

- 改名 DSH Go：桌面图标、最近任务、通知和系统设置里都叫 DSH Go。保存的图片在相册「DSH Go」，下载的文件在「下载/DSH-Go」；之前存的文件留在原处，旧对话里的文件卡片照常打开。
- 启动动画：系统启动画面无缝交接到 App 的第一帧，图标轻轻上移，DSH Go 字样随之浮现；冷启动完整播一遍，热启动可用即进。
- 自己的启动画面和桌面入口：设置 › 主题 › 启动画面 可以换成自己的图片、动图或 3 秒内的视频，选适配方式和背景色，预览一遍再用。桌面图标下新增「图片快捷方式」，用自己的图片在桌面另放一个打开 DSH Go 的入口。换桌面图标后会提示几秒后生效。
- 首次启动按功能开权限：新增一步「想让 DSH Go 帮你做哪些事」，在读写手机文件、桌宠与悬浮窗、手机操控、后台持续运行、语音输入里挑选，再逐项带你到对应的系统页面或品牌设置页，回到 App 自动确认是否已开启。无障碍遇到「受限制的设置」时有分步指引。之后在 设置 › 通用 › 系统权限 随时查看、补开。
- 离线语音输入：语音模型（约 241 MB）下载到手机上本地识别，不再依赖系统语音服务。设置 › 语音输入 可以下载、取消、重试和删除；国内网络直接可下，中断后接着下，用移动数据时先确认。首次启动选了语音输入的，引擎就绪后自动下载。
- 插件设置页：每个有设置项的插件都打开原生设置页，字段多时可以搜索，常用项在前，其余收进「高级」，离开前有未保存的改动会先确认。设置 › 引擎参数 › 插件 只列你装的插件，引擎自身的核心配置不在其中。
- 插件界面更丰富：对话里的 genui 卡片直接画成原生卡片，不再显示原始 JSON 和「让它重发」；插件视图新增空状态、图片墙、环形进度和指标趋势，可以跟随你选的配色，图标扩充到 162 个。输入框上方新增「插件」胶囊，打开本对话的插件面板；对话详情 › 插件 能打开插件提供的对话视图，打开前核对是不是你点的那一个；插件详情列出 App 里还没有位置的网页界面，一点直达网页版。
- 加号新增「本对话」：直接改这个对话的权限、开关计划模式，手机操控开着时还能改确认方式。选择模型弹层底部可以直达「管理模型」。
- 网页模式的返回键：先关掉网页里打开的弹窗、菜单、侧栏和子页面，一次一层，都关完才离开 App。
- SSH 连接的电脑上，用桌面版、终端或其他方式产生的对话，在列表里直接显示标题，不再是「未命名」；断线重连后也照常补上。
- 内置引擎升级到 DSH 0.2.1-rc.4：用 API Key 时模型列表跟随 DeepSeek 官方。所选模型需要新版引擎或当前不可用时，对话里直接说明并给出出路，不再只是「本轮出错了」。
- 图像与视频生成即将上线：App 这边已经就绪，生成插件发布后即可在对话里使用。
- 应用内更新更稳妥：屏幕上显示的版本、下载的文件和它的校验和绑定在一起，安装的一定是你看到的那个版本；安装前再次核对，不符的安装包直接丢弃，重试时按屏幕上的版本重新下载；放弃的安装不会影响下一次。
- 切换更稳：换主机后，旧主机的审批卡和提问卡随之收起，不再挡住新主机的请求；在选模型弹层打开期间换了对话，选中的模型不会落到别的对话；重连后计划、目标和团队信息会重新读取。
- 报错更清楚：订阅页的模型读不到时显示「没能读取模型」并可重试，不再误报「暂无模型」；团队消息读取失败不再显示成空收件箱；论坛通知翻页失败可重试；直接打开的 Bot 或群聊页会分别说明离线、经中转连接或 Bot 已不在。
- 其他：App 进入后台后，计时、动画和终端长按按键都会停下；进行中的提示语相邻两条不再重复；设置 › 诊断 显示引擎实际是直接启动还是兼容启动，直接启动失败后可以一键切回兼容启动，App 自身的异常也会记进诊断包；插件不能再通过界面操作改动权限模式；开源许可信息补全。

### English

- Now called DSH Go: the launcher, Recents, notifications and system settings all say DSH Go. Saved pictures go to the DSH Go album and downloads to Download/DSH-Go; files saved earlier stay where they are, and older chats still open their file cards.
- Launch animation: the system splash hands over seamlessly to the app’s first frame, where the icon rises and DSH Go fades in beneath it. A cold start plays it through; a warm start goes the moment the app is ready.
- Your own launch screen and home-screen picture: Settings › Theme › Launch screen takes a picture, an animation or a clip up to 3 s, with a fit and background colour and a preview first. Under App icon, Picture shortcut puts a separate shortcut to DSH Go on the home screen with a picture of your own. After switching the app icon, the app says the home screen takes a few seconds.
- Permissions by feature on first run: a new step, "What should DSH Go help with?", lets you pick from phone files, pet and floating window, phone control, running in the background and voice input. The app then takes you to each system or phone-maker page in turn and checks whether it's on when you come back. Accessibility gets step-by-step help when Android shows Restricted settings. Review or finish any of it later in Settings › General › System permissions.
- Offline voice input: the voice model (about 241 MB) downloads to the phone and recognises speech on the device, without relying on the system's speech service. Settings › Voice input downloads, cancels, retries and deletes it; it downloads from mainland China, resumes after an interruption and asks before using mobile data. If you picked voice input on first run, it downloads once the engine is ready.
- Plugin settings: every plugin with settings opens a native page. Long forms can be searched, the common fields come first and the rest fold under Advanced, and leaving with unsaved changes asks first. Settings › Engine parameters › Plugins lists only the plugins you installed, never the engine's own core settings.
- Richer plugin UI: genui cards in a chat draw as native cards instead of raw JSON and "Ask to resend". Plugin views gain empty states, galleries, ring progress and metric trends, can follow your colour palette, and have 162 icons to choose from. A Plugins capsule above the composer opens the chat's plugin sheet; Chat details › Plugins opens a plugin's view of the chat, checking it is the one you tapped; and plugin details list the web parts the app has no place for yet, each one tap from DSH Web.
- This chat, in the + panel: change this chat's permissions, turn plan mode on or off and, with phone control on, its confirmation style. The model sheet links straight to Manage models.
- Back in web mode closes what DSH Web has open, one layer per press (dialogs, menus, side panels, sub-pages), and only then leaves the app.
- On a computer reached over SSH, chats started in the desktop app, the terminal or anywhere else show their titles in the list instead of "Untitled chat", and keep getting them after a reconnect.
- The built-in engine is now DSH 0.2.1-rc.4: with an API key, the model list follows DeepSeek's official one. When the chosen model needs a newer engine or isn't available, the chat says so and offers a way forward instead of a bare "Something went wrong this turn".
- Image and video generation is on its way: the app side is ready, and it opens up in chats once the generation plugin is released.
- Safer in-app updates: the version on screen, the file downloaded and its checksum are bound together, so what gets installed is always the release you see. They're checked again right before installing; a package that doesn't match is discarded and Retry downloads the release on screen again; and an abandoned install can't affect the next one.
- Steadier switching: after a host change, the old host's approval and question cards close instead of covering the new host's requests; picking a model after switching chats never lands on the wrong chat; and a reconnect reads plans, goals and team details again.
- Clearer errors: a subscription whose models can't be read says "Couldn’t load models" with Retry instead of "No models"; team messages that fail to load no longer look like an empty inbox; a forum notification page that fails to load more can be retried; and a Bot or group page opened directly tells offline, relay and a Bot that's gone apart.
- Other fixes: timers, animations and held terminal keys stop when the app goes to the background; neighbouring progress lines no longer repeat; Settings › Diagnostics shows whether the engine started directly or in compatible mode, offers a one-tap switch back after a failed direct start, and the app's own errors go into the diagnostics bundle; plugins can no longer change the permission mode from their UI; and the open-source notices are complete.

## 0.9.7 · 2026-10-28

### 中文

- 设置重新整理：首页按 AI、能力、外观、通用、主机、帮助与关于分组，每一行直接显示当前状态。顶部新增搜索，旧名字、同义词都能搜到，点结果会直接跳到那一项；在抽屉里按住 ⚙ 也能进入搜索。新增「个性化」「界面」「隐私与分享」「关于 dsh-go」几页。
- 几处改名：模型渠道 → 模型，引擎 → 本机引擎，引擎设置 → 引擎参数，后台保活 → 后台运行，语音识别 → 语音输入；「自动执行命令」并入权限里的「完全权限」。抽屉身份栏的圆键改为「全部功能」，全部功能也重新分组。
- 分享卡片的二维码中间加上了 dsh-go 图标，并略微放大，截图压缩后也更好扫。链接太长、印出来扫不出的卡片不再放二维码。
- DS Bot：视图卡里的选择题和简单表单可以直接在 App 里作答提交；群聊断线或补读失败后会自动接上；全文弹层的字数加上千分位。
- 插件设置里 App 编辑不了的部分，统一显示一行「在网页版编辑此项」。插件卸载、更新、允许构建脚本时如果已经切换了主机，会提示「主机已切换，未执行」。
- 切换主机后，斜杠命令的结果、「本对话都允许」和用量统计都只作用于原来的主机和对话。

### English

- Settings, reorganised: the home page groups everything under AI, Capabilities, Appearance, General, Hosts, and Help and about, and each row shows its current state. Search at the top finds old names and synonyms and takes you straight to the setting; you can also hold ⚙ in the drawer to search. New pages: Personalization, Interface, Privacy and sharing, and About dsh-go.
- A few renames: Model providers → Models, Engine → Local engine, Engine settings → Engine parameters, Keep alive → Background running, Speech recognition → Voice input; "Run commands automatically" is now Full access under Permissions. The drawer's round button opens All features, which is regrouped too.
- Share cards carry the dsh-go icon in the middle of the QR code, a little larger so it still scans from a compressed screenshot. A card whose link is too long to scan no longer prints a code.
- DS Bot: answer choice questions and simple forms in view cards right in the app; group chats pick up again after a dropped feed or a failed catch-up read; and the full-text sheet groups its character count.
- Plugin settings the app can't edit show one "Edit this item on the web" row. Uninstalling, updating or allowing a plugin's build scripts after you've switched hosts now says "Host changed — nothing was done".
- After switching hosts, a slash command's result, "allow all in this conversation" and usage figures stay with the host and conversation they came from.

## 0.9.6 · 2026-10-28

### 中文

- 手机操控：在别的 App 里遇到需要你确认的操作，也会弹出 dsh-go 的确认卡；任务完成后回到发起它的那个对话，系统不允许自动切回时改用一条通知。手机操控 › 进阶 › 后台确认与返回，可以查看各品牌手机的设置方法。
- 插件设置原生化：多选、列表、日期、颜色、链接、滑块、折叠分组等都能直接在 App 里编辑，只有个别不支持的项会显示「在网页版编辑此项」。字段说明完整显示；保存要等主机确认，失败时保留你的输入。语音输入类插件有了自己的「语音设置」。
- 列表不再等引擎：模型、渠道、插件和对话列表在引擎启动或重连时先显示上次的结果，后台更新完成后替换；读取大列表时界面照常滑动。
- DS Bot：主机上的 DS Bot 还不支持手机端时会直接说明，并提供网页版入口；群聊达到转发上限后可以一键继续；可以为 Bot 或群聊选择工作目录、从详情页复制一个 Bot；主机还在统计用量时显示「—」而不是 0；刷新记忆时内容保留在屏幕上。
- 切换更稳：换对话或换主机后，迟到的结果不会落到别处，包括附件、撤回、分叉、重新回答、Bot 的回答与审批，以及插件的安装、卸载和更新。断线重连后，先同步完对话再允许发送。
- 输入：外接键盘在输入法上屏后按 Ctrl+Enter 即可发送，连按两次 Esc 停止；模型渠道的 Base URL 和联网搜索地址使用普通网址键盘。
- 其他：后台任务的通知显示为一行安静的状态，不再像你发出的消息；SSH 导入私钥限制在 64 KiB；定时任务读取系统时区更可靠；诊断包里记录网络（DNS）设置，便于排查连不上的问题。

### English

- Phone control: when an action needs your OK while you're in another app, dsh-go's confirmation card now appears there too. When a task ends you're taken back to the chat that started it, or, where the system doesn't allow that, you get a notification. Phone control › Advanced › Confirmations and return shows how to set this up on each phone brand.
- Native plugin settings: multi-select, lists, dates, colours, links, sliders and collapsible groups can all be edited in the app; only the odd unsupported field shows "Edit this item on the web". Field descriptions show in full, saves wait for the host to confirm, and a failed save keeps what you typed. Voice input plugins get their own Voice settings.
- Lists don't wait for the engine: models, providers, plugins and chats show their last result while the engine starts or reconnects, then update in place, and large lists load without stalling the screen.
- DS Bot: when the host's DS Bot isn't on mobile yet, the app says so and offers DSH Web. A group that hits its relay limit can carry on in one tap; Bots and groups can have a working folder; you can duplicate a Bot from its details; usage shows "—" rather than 0 while the host is still counting; and refreshing memory keeps it on screen.
- Steadier switching: after you change chats or hosts, late results never land somewhere else. That covers attachments, withdrawals, forks, regenerated replies, Bot answers and approvals, and plugin installs, uninstalls and updates. After a reconnect, the chat syncs before you can send.
- Typing: with a hardware keyboard, Ctrl+Enter sends after an IME commit and pressing Esc twice stops; a provider's Base URL and web search addresses get a normal URL keyboard.
- Other fixes: background task notices show as a quiet status line instead of looking like your own message; SSH private key imports are capped at 64 KiB; schedules read the phone's time zone more reliably; and the diagnostics bundle records network (DNS) settings to help track down connection problems.

## 0.9.5 · 2026-10-27

### 中文

- 分享重新设计：消息下方的「分享」打开同一个面板，选好范围（这条回复、选中的消息、整段对话），再选链接、图片、文件或文字。是否包含思考过程、工具调用和图片只设一次，对每种方式都生效。「我的分享链接」随时可以管理和停止分享。点赞和点踩已移除。
- 首次启动更快上手：选择在本机运行后，运行环境在后台准备，同时就能挑外观、连接 DeepSeek；进度一直显示在底部，完成后自动进入。
- 设置 › 界面新增「性能」：自动、完整、轻量。配置较低或手机发热时自动减少模糊与动效，降温后恢复。
- 语音输入更可靠：系统语音识别出错时自动改用引擎转写；可以在设置 › 对话 › 语音识别里选择方式，出错时提示具体原因。
- 对话页：内容不满一屏时从顶部开始，往上翻不再有大片空白；一轮结束时过程收起不再跳动。
- 宠物悬浮窗不会再出现两只；停止和发送只作用于当前连接，重连后也能正常停止。
- 弹出面板只保留一种关闭方式：能下拉的只有顶部把手，编辑类保留 ×；有未保存的输入时，下拉会先确认。
- 插件：原生界面支持更丰富的文字样式与配色，以及输入框、滑块、开关、下拉、日期、评分、表单、页签、折叠等控件；插件可以请你选择文件或图片；插件详情显示加载状态与原因；本地插件可以一键重载；会话页签里能直接打开插件的网页面板。
- 其他：大字号下恢复选项完整显示；本机运行环境无法启动时直接说明原因；空工作区会提示旧对话在「全部对话」里。

### English

- Sharing, redesigned: Share under a message opens one panel. Pick what to share (this reply, selected messages or the whole chat), then a link, an image, a file or text. Whether to include thinking, tool calls and images is set once and applies to every option. My shared links lets you manage or stop sharing at any time. Like and dislike are gone.
- A faster first run: after you choose to run on this phone, the runtime gets ready in the background while you pick a look and connect DeepSeek. Progress stays at the bottom, and the app opens by itself when it's done.
- Settings › Interface › Performance: Auto, Full or Light. On lower-end or hot phones, blur and motion ease off automatically and come back when it cools down.
- More dependable voice input: when the system recognizer fails, the app switches to engine transcription. Choose the method in Settings › Chat › Voice recognition; errors now say what went wrong.
- Chats: a short chat starts at the top, with no empty space when you scroll up, and a finished turn folds away without a jump.
- The pet overlay no longer shows up twice, and Stop and Send act on the current connection, so stopping still works after a reconnect.
- Sheets close one way: draggable sheets have just the handle, editing sheets keep ×, and dragging away unsaved input asks first.
- Plugins: native views get richer text styles and colours plus text fields, sliders, switches, dropdowns, dates, ratings, forms, tabs and collapsible sections; plugins can ask you to pick a file or photo; plugin details show load status and why; local plugins reload in one tap; and a session's tab can open a plugin's web panel.
- Other fixes: recovery options show in full at large text sizes; a local runtime that can't start says why; and an empty workspace points to All chats for earlier chats.

## 0.9.4 · 2026-10-27

### 中文

- 网页模式更跟手：弹出键盘不再卡顿，侧栏开合更快。
- 打开 App 更快，引擎和界面同时启动。
- 远程主机连接更可靠：兼容新版 DSH Remote 服务端，用加密私钥连接 SSH 时界面不再卡住，版本不匹配时直接提示更新；远程主机页可以关闭「连接上次使用的主机」。
- 工具读取的图片和手机截图，展开卡片就能看到缩略图。
- 在手机共享存储里新建文件不再失败；手机操控不会因为别的对话结束而提前收起或跳回 App。
- 对话里：提问卡可以选「不回答」，斜杠命令只显示一行，被插件接走的消息不再一直显示发送中，回到底部的按钮不再闪烁，横屏打字时总留着一段对话。
- 插件与模型：插件开关在列表重排后不再错位，部分插件的设置页不再空白，自定义渠道里的同名模型不再被误认成已选中。
- 其他修复：代码里的 <=、-> 不再连成一个符号；看图时顶栏不再出现灰块；新对话的默认权限不再存成只对当前对话有效的「自动」；消息里的文件链接和图片打开的是正确的文件；引擎启动卡住时会停下并说明原因。

### English

- Web mode feels snappier: the keyboard no longer stutters, and the sidebar opens and closes faster.
- The app opens faster: the engine starts alongside the interface.
- More reliable remote hosts: works with newer DSH Remote servers, SSH with an encrypted private key no longer freezes the app, and a version mismatch tells you what to update. You can turn off Connect to the last host on the remote hosts page.
- Images read by tools and phone screenshots show as thumbnails when you expand the card.
- Creating files in the phone's shared storage no longer fails, and phone control no longer wraps up or jumps back to the app when a different chat finishes.
- In chats: question cards can be skipped, a slash command shows as one row, a message a plugin picked up no longer stays "sending", the jump-to-bottom button no longer flickers, and typing on a phone on its side always leaves a strip of chat.
- Plugins and models: plugin switches stay with their plugin when the list reorders, some plugin settings pages are no longer blank, and a model with the same name in a custom provider no longer looks selected.
- Other fixes: <= and -> in code no longer merge into one symbol; the image viewer's top bar no longer shows a grey block; the new-chat default permission can no longer be saved as the current-chat-only Auto; file links and images in messages open the right file; and an engine stuck while starting stops and tells you why.

## 0.9.3 · 2026-10-26

### 中文

- 插件可以直接朗读回复，你一开口就停下，还能显示字幕。
- 内置使用说明：直接问 App 里的 AI 怎么用，回答里一点就跳到对应页面。
- 静止时更省电：历史命令不再一直转圈，宠物隐藏时不再走帧。
- 手机操控暂停后不再自动恢复，等你点「继续」。
- 消息里的文件链接可以点开；写成 example.com 的网址在浏览器打开。
- 其他修复：分叉后的提示不再挡住输入框，切换语言后插件文字立即更新。

### English

- Plugins can read replies aloud, stop the moment you start talking, and show captions.
- A built-in guide: ask the AI in the app how anything works, then tap straight to the right page.
- Less battery drain at rest: the command history no longer spins forever, and a hidden pet no longer draws frames.
- Paused phone control no longer resumes on its own; it waits for you to tap Continue.
- File links in messages now open, and addresses written like example.com open in your browser.
- Other fixes: the notice after branching a chat no longer covers the composer, and plugin text follows a language change right away.

## 0.9.2 · 2026-10-26

### 中文

- 插件可以直接用原生界面呈现：工具结果卡片、输入框上方的快捷按钮和状态条、消息长按菜单里的插件操作，以及对话详情和全部功能里的插件面板。
- 手机操控的悬浮条默认常驻，闲置时自动变淡，也可以手动收起；自动收成小球改为可选。
- 「已复制」「已保存」这类提示更短，看一眼就走。
- 在 App 里直接检查并安装内测更新。
- 其他打磨：宠物站在输入框上方最上面那一条；让 AI 装好的插件，回复一结束就能用。

### English

- Plugins can now show up natively: tool result cards, quick buttons and a status line above the composer, actions in a message's long-press menu, and plugin panels in chat details and All features.
- The phone-control floating bar now stays put by default, fades when idle and can be tucked away by hand; folding into a small ball is now optional.
- Confirmations like "Copied" and "Saved" are shorter and get out of the way.
- Check for and install beta updates right in the app.
- More polish: your pet stands on the topmost bar above the composer, and a plugin the agent installs is ready as soon as the reply ends.

## 0.9.1 · 2026-10-25

### 中文

- 「模型渠道」里自己添加的模型，可以逐个设置上下文长度、最大输出、输入类型和思考档位。
- 手机操控时，悬浮条闲置一会儿就缩成小球，不挡屏幕；任务完成后自动回到对话，悬浮条一并收起。
- 首次使用可以只连远程主机，手机上不必安装运行环境；本机运行环境随时可以在设置里安装或卸载。
- 其他细节修复与打磨。

### English

- Models you add under Model providers can each have their own context length, max output, input types and thinking levels.
- During phone control, the floating bar shrinks to a small ball when idle, out of your way. When a task is done, you're back in the chat and the bar tucks away.
- On first launch you can connect to a remote host alone, with nothing to install on the phone. Install or remove the on-device runtime any time in Settings.
- Smaller fixes and polish.

## 0.9.0 · 2026-10-25

### 中文

**宠物**

- Deepy 小鲸鱼和鲸娘住进 App，趴在输入框和思考条上，干活、等你确认、完成时各有动作和气泡。
- 打开「App 外显示」，宠物跟着你到桌面；有事冒个气泡，点一下直达那段对话。

**网页模式**

- 原生界面和网页版一键切换，下次打开停在你上次用的那个。
- 网页版里也有 App 的按键，通知、分享、切换主机都落在同一段对话上。

**横屏与平板**

- 横屏手机和平板重新排版：内容居中限宽，弹窗和分享预览按屏宽排布，横屏弹出键盘也不挤。
- 网页版横屏用官方桌面布局，避开刘海和手势条。

**English**

- 全部界面支持英文，在设置里切换，默认跟随系统。

**主题与图标**

- 全新 App 图标，界面图标整套重绘。
- 六套主题色：雾蓝、黛青、暮紫、松石、琥珀、石墨，也可以跟随壁纸或自选颜色。
- 四款桌面图标：雾蓝、夜幕、霜白、墨。
- 功能磁贴三种风格：扁平双色、极简几何、玻璃渐变。

**对话**

- 回复中途也能插话：消息先排队，点「立即发送」就打断当前回复。
- 停下时，排队的消息马上发出；没送达的标为「未发送」，可以再发或撤回。
- 过程自动折叠，插过话的回合也分段收好；长对话的过程不再缺失。

**分享**

- 分享卡片带上消息里的图片，五种模板：浅色、深色、卡片、纸张、玻璃；多轮对话可以拼成一张长图。
- 整段对话可以分享成文件或链接，对方在浏览器里回放，或在 dsh-go 里接着聊。链接端到端加密，在「我的分享链接」里管理。

**更稳**

- 系统省电拦住后台时，App 会提醒，并直达对应的放行设置，vivo、小米、华为、荣耀、OPPO 都有。
- 重置引擎默认保留界面配置和技能，已装插件和设置也可以一并保留。
- 插件的网页界面可以直接嵌在 App 里打开。
- 本机网页版只接受 App 自己的访问。

### English

**Pets**

- Deepy and Whale girl now live in the app. They perch on the composer and the thinking bar, and react when DSH is working, needs you, or is done.
- Turn on "Show outside the app" and your pet comes along to the home screen. It pops a bubble when something needs you; one tap takes you to that chat.

**Web mode**

- Switch between the native and web interfaces in one tap. The app reopens in whichever you used last.
- The web interface has the app's keys too, and notifications, sharing and host switching all land on the same chat.

**Landscape and tablets**

- New layouts for landscape phones and tablets: content stays centered, dialogs and share previews use the width, and the keyboard no longer crowds a landscape screen.
- The web interface uses the official desktop layout in landscape and keeps clear of the notch and gesture bar.

**English**

- The whole app is now available in English. Switch in Settings; by default it follows your system.

**Themes and icons**

- A new app icon, and every icon in the app redrawn.
- Six accent colors: Mist, Teal, Dusk, Aqua, Amber and Slate. Or match your wallpaper, or pick your own.
- Four home screen icons: Mist blue, Nightfall, Frost white and Ink.
- Three feature tile styles: Duotone, Geometric and Glass.

**Chats**

- Chime in while DSH is replying. Your message waits its turn, or tap "Send now" to interrupt.
- Stopping sends queued messages right away. Anything that didn't get through is marked "Not sent", ready to send again or withdraw.
- Process steps fold away on their own, including turns you chimed into, and long chats keep every step.

**Sharing**

- Share cards now include the message's images and come in five templates: Light, Dark, Card, Paper and Glass. Several rounds can be stitched into one long image.
- Share a whole chat as a file or a link. Others replay it in the browser or pick it up in dsh-go. Links are end-to-end encrypted; manage them in "My shared links".

**More reliable**

- When the system's battery saver holds DSH back in the background, the app tells you and opens the right setting, on vivo, Xiaomi, Huawei, Honor and OPPO.
- Resetting the engine keeps your interface settings and skills, and can keep installed plugins and settings too.
- Plugin web interfaces open right inside the app.
- The local web interface only answers to the app itself.
