# AGENTS.md — DSH Go Mac 工程规则（迁移包整合版）

> 本文件由 2026-12-27 迁移整理生成，合并了上游仓库文档（docs/architecture.md、docs/release.md、CONTRIBUTING.md）中仍然有效的规则、用户在本项目中的长期要求与经验教训。原始工作区 `/Users/billwgong/Desktop/oj/dsh-go-mac` 未包含 AGENTS.md；本文件仅存在于迁移包源码根目录（及对应 `.trae/rules/project_rules.md`）。若与源码/上游文档冲突，以源码为准。

## 1. 项目身份与边界
- 仓库：`BillWGong/dsh-go-mac`（第三方 macOS 客户端，AGPL-3.0；`sdk/`、`examples/` 为 MIT；`NOTICE` 与上游署名保留）。
- 上游：`ccch1mneyyy/dsh-Go`；DSH：`deepseek-ai/deepseek-harness`。与上游及 DeepSeek 官方无隶属关系。
- 名称/身份不能改：`DSH Go Mac`，Bundle ID `io.github.billwgong.dshgomac`，钥匙串兼容性（`AppSecureStorage.macKeychain` / `usesDataProtectionKeychain: false`）不能破坏。
- 不整体 SwiftUI 重写，不启动 v3.0；保留 Flutter 现有 UI 与 Mac 平台层。
- 不做 Star 激励、不恢复错误的上游更新入口、不做未授权数据传输；不伪造账号权限、实时连接、任务结果或设备资格。

## 2. 上游同步与架构约束
- 当前基线：上游 **v2.3.3**（v2.1.1 基线为 1.9.2）。共享 Dart/packages/runtime/agent-host 已同步；macOS 仍走自有 Swift 平台层与内置 DSH `0.3.0-rc.2`（`macos-r9`）。
- `isDesktop` 仅代表 Windows/Linux；macOS 用 `isMacDesktop`/`macDesktopUi`（`lib/macos/macos_support.dart`）。不要把上游桌面壳强行启用到 macOS，除非运行时协议与测试真实配套。
- 不用上游整个目录覆盖 Mac 项目；采用三方 diff（base/ours/theirs）逐文件合并并保留 Mac 专属补丁。
- 真实协议不支持的能力必须诚实降级：不添加空按钮/占位入口/模拟成功。运行时 error 不等于应用崩溃。
- 语言只支持简体中文 + English：`AppLocale._match` 仅 zh/en，其余系统语言回落 en；`AppLocale.resolve` 保持该规则；测试环境 `macTextActive == false`。
- 运行时如需升级（如 rc.2+）：必须同步 `runtime/build-runtime-macos.sh`、`runtime/locks/**`、cache key、`app/assets/runtime-macos/manifest.json`、`.github/workflows/build-macos.yml` 的版本断言（如 `macos-r9`/`0.3.0-rc.2`）与 `AppInfo.bundledEngineVersion`；禁止删检查或伪造版本通过。

## 3. macOS 独占能力保护（不可回归）
- Swift 平台层：`app/macos/Runner/MacHost.swift`（窗口/菜单/深链/动作路由）、MacNotify、MacFiles、MacVoice、MacPetOverlay、MacSkydive；新 Swift 文件必须登记到 `app/macos/Runner.xcodeproj/project.pbxproj`。
- 官方 DSH 自动发现与直连（`lib/macos/official_dsh.dart`、`official_proxy.dart`）、内置运行时（`mac_runtime.dart`）、Mac Computer Use（`mac_cua.dart`）。
- 菜单栏 Agent（`menu_bar.dart` 对应 `MacMenuBar`，`dsh/menubar` 通道）、⌥Space 快速任务（`quick_task.dart`）、系统通知审批、原生窗口/快捷键/菜单、文件/PDF/语音/桌宠、性能模式、SSH/手机连接、独立更新源/镜像、DSH Insights、隐私选择与删除。
- 交付中心 / Mission Control：`mac_tasks.dart`、`task_center.dart`、`quick_task.dart`、`chat_state.dart` 钩子；快速任务发送前必须先 `macTaskRegistryProvider.notifier.begin` 记录基线与条件，发送失败标记 failed。核验只信真实文件系统差异、mtime 窗口、真实命令退出码，不信模型自称完成；远程/无证据标未验证。
- Skydive for Mac（Beta，默认关闭）：`MacSkydive.swift` + `lib/macos/skydive_mac*.dart`。`startSession` 必须诚实返回 `skydive_service_unavailable`，不模拟连接、不绕过授权、不把屏幕/语音/标注发送到 Insights；所有采集均须用户逐项触发，标注层 `sharingType = .none` 且不进入采集画面。

## 4. DSH Insights 隐私与统计规则
- 默认关闭（Round 2 用户决策，2026-12-27：明确开启前不收集、不排队、不上传、无安装标识；可随时开启/关闭/撤回/删除）。
- 事件唯一性含 UTC 日期：服务端主键 `(install_id, event_key, day)`，客户端 wire key 带日期后缀；同日幂等取最大值，跨日累加（3+5=8）。
- 不采集聊天内容、提示词、文件路径、文件名、摘要、命令、密钥、原始错误、主机名；不新增逐设备画像；保留小样本抑制。
- 稳定性按安装日计数；UTC 当日未结束不结算 D1/D7/D30；错误细分为引擎启动/运行、Flutter、平台通道、网络等，重复错误 60s 节流。
- 服务端：`services/insights`（Node + `node:sqlite`），迁移只增量追加并保留旧数据；本地测试不触碰生产库；不部署生产服务除非用户明确要求。

## 5. 代码风格与工程卫生
- 源码与测试是唯一事实源；改功能先查 `docs/architecture.md` §3 垂线矩阵，只读目标垂线源码与单测。
- 不把已有大文件继续塞肥；新职责按模块自然拆分；拒绝过度防御性编程与脑补需求外的校验。
- 新平台通道（`dsh/*`）需同步核对对应平台注册（macOS 为 `MacHost.swift`/各 Mac*.swift；参考 `tooling/ios/CHANNEL_COVERAGE.md`）。
- 不手改生成物（l10n 由 `python3 tool/l10n_merge.py` 生成；改 parts/`*.arb` 后运行 `--check`）。
- 不删除必要校验、不跳过测试、不为了过测试伪造版本。
- 提交前：`git diff --check`、`flutter analyze --no-fatal-infos` 必须退出码 0（warning 也是失败）、最小相关测试通过。
- `/Users/billwgong/Development/flutter-sdk` 加到 PATH；测试字体 `DSH_TEST_FONT_DIR=/Users/billwgong/development/noto-cjk`。

## 6. Git / PR / 发布工作流
- 开发分支：`release-candidate/v2.4.0`；目标 `main`。只维护一个英文 Draft PR #9（`feat: prepare DSH Go Mac v2.4.0`），不新建重复 PR。
- 每个独立可验证单元立即 Commit + Push；Conventional Commits 英文（如 `fix(insights): ...`、`feat(skydive): ...`）；不制造无意义提交；不累计大量无关修改。
- 禁止：直接推 main、force push、自动合并 PR、修改上游仓库、上传凭据/私人文件/生产数据、创建正式 Tag、创建/发布 GitHub Release、部署线上服务、更新正式下载镜像、向社区发布消息。
- 正式发布仅在用户人工验收并明确要求后：用已验收的同一提交、Run ID、SHA-256 通过 `release-macos.yml` 原样发布，不重新构建；tag 在验收提交上创建。
- 若需重新构建：必须先说明原因、作废旧候选，等待新的 Actions Run；不得伪造 Run ID；本地脚本构建须注明缺少 Run ID。

## 7. 安全与凭据
- 不把 API Key、GitHub Token、SSH 私钥、Cookie、生产数据库密码写入源码/文档/日志/迁移包；凭据走钥匙串/环境变量/GitHub Secrets。
- 网络访问优先用本机代理 `http://127.0.0.1:12450`（仅进程环境变量 `https_proxy`/`http_proxy`，不改全局配置）。
- 测试使用隔离环境，不修改用户真实应用数据；涉及 HTTP 地址保持安全默认，不把真实密钥暴露给明文链路。
- 仓库中 `packages/dartssh2/test/fixtures/` 的 SSH 私钥与测试中的 `sk-`/`ghp_` 字符串为上游测试夹具/假数据，不是真实凭据；不要替换为真实密钥。

## 8. 诚实验收标准
- 只有所有必要检查真实通过并取得正式候选产物才可标 `BUILD COMPLETE — AWAITING HUMAN APPROVAL`；存在关键阻塞时标 `BLOCKED — RELEASE NOT READY`。
- 必须如实列出未完成项、未验证项、残余风险、已知限制；未实测的性能不得编造数字。
- 当前 v2.4.0 状态：候选包已构建校验，但全量测试未全绿、性能未实测、运行时 rc.1 限制 → 仍为 BLOCKED，等待人工决定，未发布。

## 9. 最新战略（2026-12-27 记录，仅规划未实施）
采用 **Upstream-first**：获取并分析上游最新 macOS 源码与 DMG → 逐文件体积审计 → 分析上游构建/运行时分发机制 → 在 AGPL 允许范围内同步上游已实现而本项目缺失的功能 → 优先复用成熟模块 → 完整保留 DSH Go Mac 独占功能/品牌/隐私 → 降低包体、内存与同步成本 → 同设备同条件性能对比 → 全量测试通过后再发布。详见 `handoff/ROADMAP.md` 与 `handoff/NEXT_AGENT_PROMPT.md`。
