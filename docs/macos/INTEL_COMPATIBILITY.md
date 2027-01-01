# Intel（x86_64）兼容性说明（2.4.1-rc.2）

对应 Issue #10：「Intel x86_64 启动失败：Bad CPU type in executable（v2.1.1 仅发布 arm64 runtime）」。

## 1. 架构审计结论

| 层 | 审计结果 | 处理 |
| :--- | :--- | :--- |
| Flutter macOS App | `flutter build macos --release` 产出 `arm64 + x86_64` 通用二进制；打包脚本用 `ditto --arch` 按目标架构裁剪 | `tooling/build-macos.sh --arch arm64\|x64` |
| Node.js 运行时 | Node 24.22.3 有官方 `darwin-x64` 发行版 | `runtime/build-runtime-macos.sh` 按 `ARCH` 下载对应包，交叉构建时用 `file` 与 `node_version.h` 校验架构与版本 |
| DSH 原生依赖 | 锁文件里的平台可选包都有 `darwin-x64`：`@koromix/koffi-darwin-x64`、`@img/sharp-darwin-x64`、`@vscode/ripgrep-darwin-x64`、`node-addon-require-builtin-darwin-x64`、`sherpa-onnx-darwin-x64`、`@deepseek-ai/libreoffice-kit-darwin-x64`、`@deepseek-ai/node-addon-system-darwin-x64`、`node-pty/prebuilds/darwin-x64` | 交叉构建用 `npm ci --os=darwin --cpu=x64 --ignore-scripts` 装目标平台可选包，并逐个断言存在（缺任何一个直接失败） |
| CUA（Mac 操控） | `@deepseek-ai/dsh-cua-macos/native/bin/` 同时带 `darwin-arm64` 与 `darwin-x64` 的 `DSH Computer Use.app`（实测 x64 helper 为 `Mach-O 64-bit executable x86_64`） | 不需要降级；`cuaHelperPath` 按进程 abi 解析 `darwin-<abi>` |
| 应用 Dart 逻辑 | `main.dart` 原先无条件阻止 Intel Mac；`mac_runtime.dart` 不校验 manifest 架构，CUA helper 路径写死 `darwin-arm64` | 改为：仅当内置运行时 manifest 的 `abi` 与当前进程一致时才进入主界面；安装/启动运行时前校验 `abi`；不支持页增加「打开发布页」按钮 |
| 打包脚本 | 只按 `arm64` 裁剪、`lipo` 断言写死 `arm64`、DMG 名写死 `macos-arm64` | 参数化为 `--arch`，断言目标架构，DMG 名 `dsh-go-mac-<版本>-macos-<arch>[-slim].dmg` |
| 资源隔离 | assets 目录可能同时放两个架构的归档，构建会把无关归档一起打包 | 打包时删除非目标架构的 `runtime-*.tar.*`（实测修复前 x64 包 321 MB，修复后 194 MB） |
| CI | 单任务只构建 arm64，且 `macos-26` 没有 runner | 改为 arm64 / x64 独立任务（`macos-15`），按架构隔离缓存，产物校验架构（本轮未在 Actions 上触发） |

## 2. 验证等级

| 等级 | 状态 | 证据 |
| :--- | :--- | :--- |
| Cross-compilation passed | **通过** | 在 Apple Silicon（M1）上构建 x64 运行时：`ARCH=x64 bash runtime/build-runtime-macos.sh` 成功，manifest `abi=x64 / platform=darwin-x64`，归档 `runtime-x64.tar.xz` 141,778,256 B（135 MiB），解包 729 MiB；x64 App 用 `bash tooling/build-macos.sh --arch x64 --dmg` 构建成功 |
| Binary architecture verified | **通过** | 运行时：`node` = `Mach-O 64-bit executable x86_64`，`node-pty/prebuilds/darwin-x64/pty.node` = `x86_64`，`@koromix/koffi-darwin-x64/.../koffi.node` = `x86_64`，`dsh-cua-native` = `x86_64`；App：`lipo -archs Contents/MacOS/dsh_go` = `x86_64`，打包脚本逐文件检查所有 Mach-O 均为 `x86_64`；DMG 内只有 `runtime-x64.tar.xz`，`codesign --verify --deep --strict` 通过（ad-hoc） |
| Rosetta execution verified | **通过** | 在 M1 上安装 Rosetta 2，用 `arch -x86_64` 启动 x64 App（`DSH_GO_ISOLATED_HOME` 隔离）：x64 Node 在启动约 10 秒内被拉起并监听 `127.0.0.1`（`/` 返回 401、第二端口返回 404），持续运行 60 秒稳定；通过 `NSRunningApplication.terminate()` 正常退出耗时 1.27 s，退出后无残留进程。另外手动运行 x64 引擎 `dsh web --patch … --no-open` 也正常打印 token 行并服务 |
| Real Intel hardware verified | **未验证** | 本机只有 Apple Silicon，没有 Intel Mac 可测；因此不宣称 Intel 已完成真机验收 |

## 3. 行为变化

- **Apple Silicon 原生**：不受影响，默认构建与运行时仍为 arm64。
- **Apple Silicon + Rosetta（x64 进程）**：保留每版本一次的提示，不阻断；x64 包在 Apple Silicon 上会以 Rosetta 运行。
- **Intel Mac**：只有安装 x64 包（x64 App + x64 运行时）才进入主界面；只装了 arm64 包时仍显示「此 Mac 不受支持」页，并新增「打开发布页」按钮，不会下载或启动不兼容的二进制。
- **架构不匹配的运行时**：manifest 写了 `abi` 且与当前进程不一致时，`install()` 与 `start()` 都在执行前拒绝，错误码 `arch_mismatch`，文案为「运行环境（x64）与当前进程（arm64）架构不一致，请安装对应架构的 DSH Go Mac 安装包。」；旧运行时 manifest 没有 `abi` 时不拒绝（保持兼容）。

## 4. 未验证与风险

- **没有 Intel 真机证据**：首次打开、Gatekeeper 拦截、通知权限、菜单栏、CUA 权限流程、电源/热状态下的自动性能档都未在 Intel Mac 上实测。
- **Rosetta 性能**：x64 包在 Apple Silicon 上通过 Rosetta 运行，性能低于原生 arm64；这只用于兼容验证，不推荐 Apple Silicon 用户使用 x64 包。
- **签名**：x64 DMG 与 arm64 一样是 ad-hoc 签名、未公证。
- **CI**：x64 的 GitHub Actions 任务已写入工作流但本轮未触发（本地构建为主，避免无谓配额）。
