# 测试报告（2.4.1-rc.2）

环境：macOS 27.3（26C62）arm64，Apple Silicon M1 8 GB，Xcode 27.3，Flutter 3.47.7（Dart 3.13.5），Node v26.10.0（仅用于运行 Insights 服务端测试与构建 Dashboard），Python 3.9.6（系统自带）。

## 1. 汇总

| 检查 | 结果 | 通过 | 跳过 | 失败 | 备注 |
| :--- | :--- | ---: | ---: | ---: | :--- |
| `flutter analyze --no-fatal-infos`（app） | 通过（退出码 0） | — | — | 0 | 23 条 info，全部为既有（private type in public API、prefer_initializing_formals、use_null_aware_elements、unnecessary_import、curly_braces） |
| 任务生命周期定向测试（`mac_tasks_test`、`mac_task_recovery_test`、`mac_turn_test`） | 通过 | 20 | 0 | 0 | 含新增：重连快照结算、运行中恢复、无结束记录不判完成、重复结算、重启恢复、活动状态 |
| `test/insights/cua_events_test.dart`（新增） | 通过 | 1 | 0 | 0 | 真实 tool/call → cua_exec、非错误 tool/result → cua_ok |
| `mac_architecture_test`、`mac_runtime_test`、`mac_runtime_lifecycle_test`、`mac_runtime_bridge_test`、`test/insights` | 通过 | 64 | 1 | 0 | 含新增 manifest abi 校验测试；1 个 live 用例按设计跳过 |
| `test/update`（不含 golden） | 通过 | 273 | 1 | 0 | 含更新源、下载、DMG 安装、状态机 |
| `test/update`（含 golden） | 9 个 golden 失败 | — | — | 9 | 既有字体栅格化差异，见 §4 |
| `flutter test test/chat test/insights test/macos`（全量） | 2752 通过 / 191 失败 | 2752 | 5 | 191 | 失败项集中在 golden 用例；见 §4 |
| Insights 服务端 `npm run typecheck` | 通过 | — | — | 0 | `tsc --noEmit` |
| Insights 服务端 `npm test` | 通过 | 24 | 0 | 0 | 含新增 `metrics.test.ts` 2 项 |
| Dashboard `npm run build` | 通过 | — | — | 0 | `tsc --noEmit && vite build`（249.7 kB JS / 10.9 kB CSS） |
| `python3 -m unittest discover -s tooling -p 'test_*.py'` | 67 通过 / 4 既有失败 | 67 | 0 | 4 | 均为既有/环境限制，见 §4 |
| `tooling/test_build_macos_arch.py`（新增） | 通过 | 4 | 0 | 0 | 构建脚本架构参数化静态契约 |
| `git diff --check` | 通过 | — | — | 0 | 无空白错误 |
| `python3 tooling/check_docs_hygiene.py` | 126 条（与 main 基线相同） | — | — | 0 新增 | 未引入新的文档卫生违规 |

## 2. 构建与运行时

| 项 | 结果 |
| :--- | :--- |
| `ARCH=arm64 bash runtime/build-runtime-macos.sh` | 成功；manifest `macos-r9 / abi arm64 / darwin-arm64 / DSH 0.3.0-rc.2`；`runtime-arm64.tar.xz` 132,941,576 B（126.8 MiB），解包 713 MiB |
| `ARCH=x64 bash runtime/build-runtime-macos.sh` | 成功；manifest `abi x64 / darwin-x64`；`runtime-x64.tar.xz` 141,778,256 B（135.2 MiB），解包 729 MiB；原生依赖逐个校验通过 |
| x64 运行时二进制架构 | `node`、`pty.node`、`koffi.node`、`dsh-cua-native` 均为 `x86_64`（`file` / `lipo -archs`） |
| `bash tooling/build-macos.sh --dmg`（arm64） | 成功，约 6 分钟（Dart release 编译约 5 分钟 + Xcode 链接/签名/DMG） |
| `bash tooling/build-macos.sh --arch x64 --dmg` | 成功（增量构建约 3 分钟） |
| `bash tooling/build-macos.sh --arch arm64 --slim --dmg` | 成功 |
| `bash tooling/build-macos.sh --arch x64 --slim --dmg` | 成功 |

## 3. 安装包验证

| 产物 | 大小 | hdiutil verify | 挂载后检查 |
| :--- | ---: | :--- | :--- |
| `dsh-go-mac-2.4.1-rc.2-macos-arm64.dmg` | 190,986,594 B（182.1 MiB） | VALID | bundle id `io.github.billwgong.dshgomac`；`CFBundleShortVersionString=2.4.1.2`、`CFBundleVersion=7`；`lipo -archs dsh_go` = `arm64`；`codesign --verify --deep --strict` 通过（ad-hoc）；App 238 MB；`runtime-macos/` 含 `manifest.json`（abi arm64）与 `runtime-arm64.tar.xz` |
| `dsh-go-mac-2.4.1-rc.2-macos-x64.dmg` | 203,619,858 B（194.2 MiB） | VALID | 同上；`lipo -archs` = `x86_64`；App 253 MB；`runtime-macos/` 只含 `manifest.json`（abi x64）与 `runtime-x64.tar.xz`（修复前曾误带 arm64 归档，已修正并重打包） |
| `dsh-go-mac-2.4.1-rc.2-macos-arm64-slim.dmg` | 57,661,602 B（55.0 MiB） | VALID | `lipo -archs` = `arm64`；App 112 MB；`runtime-macos/` 只有 `manifest.json`（abi arm64），无归档；codesign 通过 |
| `dsh-go-mac-2.4.1-rc.2-macos-x64-slim.dmg` | 见 BUILD_INFO.json | VALID | `lipo -archs` = `x86_64`；只有 `manifest.json`（abi x64） |

说明：`CFBundleShortVersionString` 为 `2.4.1.2` —— Xcode 的版本号只接受数字段，Flutter 把 `2.4.1-rc.2` 规范化为 `2.4.1.2`；应用内显示的版本来自 `AppInfo.version`（`2.4.1-rc.2 (7)`），更新检查在原生版本号无法解析时回退到该值。这是 RC 版本号的已知外观差异，不影响更新比较。

## 4. 失败项分类

| 失败 | 数量 | 分类 | 证据 |
| :--- | ---: | :--- | :--- |
| Golden 测试（`activity_strip_golden_test`、`update_golden_test` 等） | 191（全量运行）+ 9（update） | **Pre-existing failure / 环境差异** | 在未修改的 `main`（956ca526）独立 worktree 上运行 `test/chat/activity_strip_golden_test.dart` 复现同样的 4 个失败；差异图显示文字字形栅格化不同、布局与形状一致。未批量更新 golden 文件 |
| `tooling/test_build_number.py` 导入失败 | 1 error | **环境限制** | 系统 Python 3.9.6 无法在运行时求值 `datetime | None` 类型注解（需要 3.10+） |
| `tooling/test_release_assets.py` 导入失败 | 1 error | **环境限制** | 直接运行模块时 `apk_delta` 不在导入路径（unittest discover 下才在） |
| `tooling/test_phone_compare.py` hardlink 用例 | 1 error | **环境限制** | Python 3.9.6 的 `PosixPath` 没有 `hardlink_to` |
| `test_check_docs_hygiene.py` 的 AGENTS.md 规则 | 1 failure | **Pre-existing** | `AGENTS.md` 引用被 `.gitignore` 的 `app/assets/runtime-macos/manifest.json`；main 上同样失败 |

## 5. 无法自动验证（NOT VERIFIED）

- 真实模型 API 的完整任务流程（需要用户 API Key，会产生费用）。
- 外部 Agent CLI（Codex / Claude Code / ACP）真实对话。
- 真实 SSH 主机、DSH Remote 账号登录与多设备配对。
- 真实 Intel Mac 硬件（x64 构建、二进制架构与 Rosetta 运行已验证；无 Intel 真机）。
- Apple Developer ID 签名、公证、Gatekeeper 放行与 Hardened Runtime。
- 首次安装 UI 路径（引导页点击「本机」→ 解压 → 引擎启动）与首次安装耗时。
- 长会话渲染、多会话切换、大代码块、桌宠渲染的逐项基准。

## 6. 人工验收

见 `MANUAL_QA.md`。
