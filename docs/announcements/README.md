# DSH Go Mac 公告中心 · 维护说明

公告是一份静态 JSON 文件，App 只读取它，不执行任何远程代码，也不上传任何设备信息。
改完公告文件提交到 `main` 即可推送，不需要发版，也不需要登录任何后台。

## 文件位置与读取地址

| 用途 | 地址 |
| --- | --- |
| 唯一需要维护的文件 | `docs/announcements/announcements.json`（仓库 `main` 分支） |
| App 首选读取地址（GitHub Pages，自定义域名） | `https://dsh.billw.top/announcements/announcements.json` |
| 回退 1（raw，提交后立即生效） | `https://raw.githubusercontent.com/BillWGong/dsh-go-mac/main/docs/announcements/announcements.json` |
| 回退 2（jsDelivr 镜像） | `https://cdn.jsdelivr.net/gh/BillWGong/dsh-go-mac@main/docs/announcements/announcements.json` |

App 按顺序尝试上面三个地址，取第一个合法的文档；任一地址成功即停止。文档上限 256 KB。
Pages 通常 1–2 分钟部署完成，raw 回退在 push 后即可读取，因此公告最迟几分钟内可被客户端获取。

## 发布一条公告（最短步骤）

1. 复制 `docs/announcements/template.json` 里的条目到 `docs/announcements/announcements.json` 的 `announcements` 数组。
2. 填写字段（见下表），`id` 用一个新的、只含小写字母/数字/`.-_` 的短名；新公告 `revision` 从 `1` 开始。
3. 提交并推送到 `main`：`git add docs/announcements/announcements.json && git commit -m "docs(announcements): …" && git push origin main`。
4. 1–2 分钟后打开 `https://dsh.billw.top/announcements/announcements.json` 确认内容。
5. 验证格式：`python3 tooling/check_announcements.py docs/announcements/announcements.json`（与客户端相同的校验规则）。

客户端每 30 分钟最多自动刷新一次（失败后按 1 分钟 / 5 分钟 / 30 分钟退避），也可以在「设置 › 公告中心 › 刷新」手动刷新。
公告中心始终显示缓存，无网络时显示上次成功获取的内容。

## 字段说明

| 字段 | 必填 | 说明 |
| --- | --- | --- |
| `id` | 是 | 唯一标识，`^[a-z0-9][a-z0-9._-]{0,63}$`。同一 `id` 再次出现且 `revision` 更大时视为“公告已更新”。 |
| `revision` | 是 | 修订版本，整数 1–100000。改内容后 +1，已读/不再提醒的用户会重新看到未读提示；重要公告会再弹一次。 |
| `title` | 是 | `{"zh": "…", "en": "…"}`，每种语言 ≤ 80 字；只填一种语言时两种语言都用它。 |
| `body` | 是 | `{"zh": "…", "en": "…"}`，每种语言 ≤ 2400 字，纯文本，保留换行。 |
| `publishedAt` | 是 | ISO 8601 时间（建议带 `Z`，UTC）。晚于当前时间时公告不会展示。 |
| `startsAt` | 否 | 开始展示时间（UTC）。到点前不展示、不计未读、不弹窗。 |
| `expiresAt` | 否 | 过期时间（UTC）。到点后自动进入“历史公告”，不再提示。 |
| `minVersion` / `maxVersion` | 否 | 适用的 App 版本范围（含端点），如 `"2.4.0"`。用于只给特定版本看。 |
| `platforms` | 否 | 数组，默认 `["macos"]`；可选 `macos` / `windows` / `linux` / `android` / `ios` / `all`。 |
| `type` | 否 | `general`（普通公告，默认）/ `important`（重要通知）/ `update`（版本更新）/ `maintenance`（服务维护）/ `festival`（节日活动）。 |
| `level` | 否 | `low` / `normal`（默认）/ `high`。`type=important` 或 `level=high` 的公告会弹一次可关闭的弹窗；其余只在公告中心显示未读提示。 |
| `dismissible` | 否 | 默认 `true`。为 `false` 时弹窗不提供“不再提醒”，但仍可关闭/知道了。 |
| `action` | 否 | `{"zh": "按钮文字", "en": "Button label", "url": "https://…"}`。按钮文字每种语言 ≤ 32 字；**只允许 `https://` 链接**。 |

## 展示与打扰规则

- **未读提示**：未读的生效公告会在「设置 › 公告中心」行显示克制的未读徽标（`N 条未读`）。
- **弹窗**：仅 `type=important` 或 `level=high` 的公告会弹窗，每个 `revision` 只弹一次；用户关闭（×）后本修订不再弹，仍未读；「知道了」标为已读；「不再提醒」后不再弹、不计未读。
- **标记已读 / 关闭 / 不再提醒**：公告中心每条公告都有；「关闭」把公告移到历史公告，「不再提醒」保留在列表但不再提示。
- **修订更新**：`revision` 增大后，之前的已读/不再提醒/关闭记录自动失效，按新修订重新提示。
- **不与其它启动提示叠加**：首次引导未完成、更新弹窗已弹出、或当前有页面/弹层打开时，公告弹窗延后到下次启动；未读徽标不受影响。
- **内容安全**：只接受纯文本，不解析 HTML/Markdown，不执行脚本；链接仅 `https://`；单条超长或格式错误会被客户端丢弃，不影响其它公告。
- **隐私**：请求只带固定 User-Agent（`dsh-go-mac-announcements/1`），不带 cookie、安装 ID、设备信息或聊天内容；与 Insights 无关（不依赖、不上报）。

## 常见操作

- **改错字 / 更新内容**：改文本并把该条 `revision` +1（例如 `1` → `2`）。
- **提前下线**：把 `expiresAt` 改成过去的时间（或直接删除该条）。
- **发紧急/重要通知**：`"type": "important", "level": "high"`，客户端下次启动（或刷新后下次启动）弹一次可关闭的弹窗。
- **节日活动**：`"type": "festival"`，建议 `level: "low"` 走非阻塞未读提示，配 `startsAt`/`expiresAt` 限定时间。

## 客户端校验规则（摘要）

- 文档：`{"schema": 1, "announcements": [...]}`，最多 50 条；同一 `id` 多条时保留 `revision` 最大的一条；不合法的条目静默跳过。
- 时间比较使用 UTC；`publishedAt` 必须是合法 ISO 8601；`startsAt`/`expiresAt` 若提供必须合法且 `expiresAt > startsAt`。
- 版本范围使用语义化版本比较；`minVersion > maxVersion` 的条目被丢弃。
- `action.url` 必须是 `https` 且含主机名；否则仅丢弃该按钮。
