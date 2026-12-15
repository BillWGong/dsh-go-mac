# Mac 操控：DSH 官方 Computer Use（macOS 14+）

> 产品名：**DSH Go Mac**。

## 结论

Mac 操控直接使用 DSH 0.3 自带的 **Computer Use**，不自研 AX/CGEvent 控制层，也不再桥接
Peekaboo。引擎加载官方插件：

- `@deepseek-ai/dsh-computer-use`：注册 `computer` 工具与操作系统无关的会话/授权逻辑。
- `@deepseek-ai/dsh-cua-macos`：macOS 原生 provider，启动签名的 **DSH Computer Use.app**。

要求 **macOS 14+**；macOS 12–13 页面显示「未就绪」，不启动 helper，也不注册工具。

这样做的原因：官方 CUA 是 DeepSeek 为 **DeepSeek-V4.1-Flash-1214** 的 computer use 能力配套的
执行层，读取辅助功能树 + 截图，并带有按应用授权、系统键鼠申请和活动读取等产品化边界，
比通用 MCP 桥接更贴合新模型的工具调用方式。

## 架构

```
DSH 引擎（bundled runtime）
  └─ @deepseek-ai/dsh-computer-use（工具与授权）
       └─ @deepseek-ai/dsh-cua-macos（原生 provider）
            └─ DSH Computer Use.app
                 └─ Screen Recording + Accessibility
```

- 工具名是 `computer`（PTC 预设）或 `computer_run_code`（其他预设），由 DSH 的 provider 注册。
- helper 随 `@deepseek-ai/dsh-cua-macos` 包分发在运行时 tar 里，不进入 Flutter assets 的
  顶层资源，避免其它平台也跟着变大。
- 首次使用某个应用时，CUA 会通过 DSH 的提问卡请求授权；可选「本次允许」或「始终允许」。
  高风险操作（系统键鼠、启动应用）会单独询问。
- `mac-cua.json`（0600）记录总开关；`macLaunchOverlay` 只有在 macOS 14+、已开启且 helper
  存在时才插入 `cua-provider-registry` 与 `cua-macos` 两个 entry。

## 设置行为

设置 → Mac 操控：

- **开关**：写 `mac-cua.json` 后重启本机引擎，让 CUA entry 挂载/移除。
- **权限**：屏幕录制、辅助功能；「去授权」调用 helper 的 `requestPermission`，helper 会显示
  自己的引导窗口并跳到对应的系统设置页。权限记在 **DSH Computer Use** 名下，不是 DSH Go Mac。
- **工作方式**：默认后台操作，不抢前台；个别应用需要系统键鼠时由模型发起申请，
  用户批准后才使用。
- 官方 DSH 模式下不加载 CUA（工具属于内置引擎）；页面会提示先切回内置引擎。

### macOS 12–13

`MacCuaClient.status()` 返回 `supported=false`，页面显示「模块还没有就绪」。
不启动 helper、不请求权限、不注册 CUA。

## 打包与升级

- 运行时锁文件 `runtime/locks/dsh-0.3.0-rc.1-macos/` 在 DSH 依赖之外加入
  `@deepseek-ai/dsh-cua-macos@0.3.0-rc.1`，`npm ci` 时随运行时一起安装。
- `runtime/build-runtime-macos.sh` 打包前校验 manifest 与 `macos-r8`；helper 的签名由
  DeepSeek 官方提供，安装运行时后用 `xattr -dr com.apple.quarantine` 去掉隔离属性并
  `codesign --verify --strict` 校验。
- 升级 DSH 时同步升级 cua-macos 版本，并在 macOS 14+ 实机上验证权限、授权提问和
  `computer` 工具。
- 许可：DSH 与 cua-macos 均为 MIT；见 `THIRD_PARTY_NOTICES.md` 和 App 内的许可页。

## 验证

1. macOS 14+：开启设置 → 授权屏幕录制与辅助功能 → 引擎日志出现 `cua-macos`，工具列表出现
   `computer`。
2. 让模型打开一个普通应用并点击/输入；首次应出现应用授权提问卡。
3. 关闭开关 → 引擎重启 → 工具消失，helper 不再被调用。
4. macOS 13：页面显示未就绪；没有 `DSH Computer Use` 进程和 CUA 工具。
5. 从浏览器下载的 DMG：helper 去隔离后可正常启动，签名校验通过。

## 已知限制

- 权限授予的是 `DSH Computer Use.app`；更新运行时后如果 helper 路径变化，TCC 仍按签名和
  bundle id 识别，个别系统版本可能要求重新授权。
- 密码管理器、银行/支付类 App、系统设置/钥匙串等高风险目标仍建议不要授权。
- macOS 12–13 没有 Mac 操控。
