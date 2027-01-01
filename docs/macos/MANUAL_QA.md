# 人工验收步骤（2.4.1-rc.2）

自动化测试覆盖不到的部分需要真人操作确认。每项写明预期结果与本次自动化/本地已验证的部分。

## 0. 准备

- 一台 Apple Silicon Mac（macOS 12+；Mac 操控需要 macOS 14+）；有 Intel Mac 时额外验证 x64 包。
- 安装包目录：`dist/v2.4.1-rc.2/`（见交付报告中的绝对路径）。
- 若担心影响正在使用的应用数据，可先备份 `~/Library/Application Support/io.github.billwgong.dshgomac`。
- 验收时如需隔离数据（不读写真实偏好、钥匙串、运行时与会话），可从终端用
  `DSH_GO_ISOLATED_HOME=/tmp/dsh-qa-home "/Applications/DSH Go Mac.app/Contents/MacOS/dsh_go"` 启动；
  正常双击启动不受影响。

## 1. 安装包校验

```bash
cd dist/v2.4.1-rc.2
shasum -a 256 -c SHA256SUMS.txt
hdiutil verify dsh-go-mac-2.4.1-rc.2-macos-arm64.dmg
hdiutil attach dsh-go-mac-2.4.1-rc.2-macos-arm64.dmg -nobrowse -readonly
APP="/Volumes/DSH Go Mac/DSH Go Mac.app"
codesign --verify --deep --strict "$APP" && echo SIGNED_OK
/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist"   # 期望 2.4.1-rc.2
/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$APP/Contents/Info.plist"              # 期望 7
lipo -archs "$APP/Contents/MacOS/dsh_go"                                                    # 期望 arm64（x64 包为 x86_64）
spctl -a -vv "$APP" || true                                                                  # 预期 rejected（ad-hoc、未公证）
hdiutil detach "/Volumes/DSH Go Mac"
```

预期：SHA-256 全部 OK；`codesign` 通过；版本号与架构正确；`spctl` 为 rejected 是预期结果（未绕过系统安全检查）。

## 2. 首次安装与启动

1. 把 **DSH Go Mac** 拖进「应用程序」，覆盖旧版本（若已安装）。
2. 首次打开如被 Gatekeeper 拦截：右键 →「打开」，或 `xattr -dr com.apple.quarantine "/Applications/DSH Go Mac.app"`。
3. 选择「本机」并等待内置引擎安装完成；配置模型（或连接已有官方 DSH / 远程主机）。
4. 发送一条消息，确认收到回复。

预期：引擎安装成功，状态变为运行中；对话正常。

## 3. 任务生命周期（需要真实模型 API Key）

1. 打开任意本地项目会话，按 <kbd>⌥</kbd> <kbd>Space</kbd> 发起「快速任务」，在「添加交付条件」里填写一个期望生成的文件。
2. 任务进行中：
   - 菜单栏显示进度；Mission Control 显示「运行中」。
   - 需要批准工具调用时，Mission Control 显示「等待批准」；需要回答问题时显示「等待输入」。
3. 任务结束：
   - 文件确实在任务窗口内创建或更新 → 状态「等待验收」，点「验收」后变为已完成。
   - 文件没变化或验收命令退出码非 0 → 不会显示为待验收。
4. 取消与失败：在运行中停止任务 → 显示「已取消」；用错误的 API Key 触发失败 → 显示「失败」，两者不同。
5. 断线与重连（远程主机或本机关闭 Wi-Fi 均可）：
   - 断开后任务显示「连接中断」，不会显示完成。
   - 重连后：回合仍在运行则回到「运行中」；已在断线期间结束则按真实结果结算（完成/失败/取消）。
6. 应用重启：任务运行中直接退出应用并重新打开 → 该任务显示「连接中断」，不会永久停在「运行中」。
7. 关闭 DSH Insights 后重复第 1–6 步，行为一致。

## 4. DSH Insights

1. 新装或重置后打开「设置 → 隐私与分享」：统计默认关闭，且没有任何安装标识。
2. 明确开启后：出现待发送的聚合条目；不包含聊天文本、文件路径、命令或密钥。
3. 关闭或删除数据：立即停止采集/上传；删除后安装标识清空。
4. （管理员）Dashboard：能看到「关键指标」与「遥测覆盖率（按客户端版本）」；样本不足的指标显示「样本不足」或「不可计算」；Copy for AI 导出包含 `metrics`、`coverage` 与限制说明。

## 5. 更新

1. 「设置 → 关于」手动检查更新：2.4.1-rc.2 是测试版本，正式用户不会被推送；检查更新应看到最新正式版 v2.4.0（或已是最新）。
2. 旧版本升级（可选，需要 2.1.1 安装包）：安装 2.1.1 → 打开 → 检测到 2.4.0 → 下载 → 打开 DMG 拖入 Applications。若镜像未补 2.4.0 文件，下载会回退到 GitHub / gh-proxy.com（见 `KNOWN_ISSUES.md` §1.1）。
3. 下载失败时应显示失败原因并可重试；已下载文件校验失败不会被打开。

## 6. 原生 macOS 体验回归

- 窗口：红绿灯不遮挡标题/返回按钮/侧栏；透明标题栏可拖动、双击缩放；全屏与窄窗口版式正常。
- 菜单栏：关窗后任务继续，菜单栏可看进度并重新打开窗口。
- 系统通知审批：请求出现时直接从通知允许/拒绝。
- 文件拖放、剪贴板图片/文件粘贴、Finder 打开文件、PDF 预览。
- 桌宠浮窗、深色/浅色模式、键盘导航（Esc、⌘, 设置、⌘Q 退出确认）。
- 2027 元旦彩蛋：当天首次正常启动播放一次（可点击/Esc 跳过）；公告中心只提示一次重要公告；登录项后台启动不弹彩蛋。
- 正常退出后 `pgrep -fl "DSH Go Mac|dsh-web|node"` 不应有本次启动留下的进程。

## 7. Intel / Rosetta（如提供对应产物）

- Apple Silicon 上以 Rosetta 运行 x64 应用：`arch -x86_64 "/Applications/DSH Go Mac.app/Contents/MacOS/dsh_go"`，确认提示一次 Rosetta 提示，功能可用。
- 真实 Intel Mac：安装 `dsh-go-mac-2.4.1-rc.2-macos-x64.dmg`，确认能进入主界面、安装 x64 运行时、对话正常；只安装 arm64 包时应看到不受支持页与发布页入口。

## 8. 无法在本机自动化验证的项目（NOT VERIFIED）

- 真实模型 API 的完整任务流程（需要用户自己的 API Key，且会产生费用）。
- 外部 Agent CLI（Codex / Claude Code / ACP）真实对话。
- 真实 SSH 主机与 DSH Remote 账号登录、多设备配对。
- 真实 Intel Mac 硬件。
- Apple Developer ID 签名与公证。
