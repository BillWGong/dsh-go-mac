# DSH Insights 服务端变更说明（2.4.1-rc.2）

本文件说明 2.4.1-rc.2 对 `services/insights`（Node + `node:sqlite`）的改动、兼容性、迁移、回滚与部署步骤。
本次改动**不修改生产环境**，也未自动部署任何服务。

## 1. 改动范围

| 文件 | 改动 | 是否影响存储 |
| :--- | :--- | :--- |
| `services/insights/src/store.ts` | `analytics()` 新增 `metrics` 与 `coverage` 两个只读聚合块；沿用已有的 `features`、`activation`、`updateFunnel` 去重口径 | 否（只读查询） |
| `services/insights/dashboard/src/api.ts` | 类型补充 `Metric`、`CoverageRow` 与 `metrics` / `coverage` 字段 | 否 |
| `services/insights/dashboard/src/App.tsx` | 新增「关键指标」与「遥测覆盖率（按客户端版本）」两块；错误类别标注「影响 N 台（去重）」 | 否 |
| `services/insights/dashboard/src/Share.tsx` | Copy for AI 说明新增指标口径、样本量与限制 | 否 |
| `services/insights/test/metrics.test.ts` | 新增 2 个测试：指标分子/分母/样本/充分性、按版本覆盖率、缺失信号为 null 而非 0 | 否 |

来自 PR #11 的同一服务端改动（已在 2.4.1 集成分支中）：

- 同日升级快照按 `(install_id, event_key, day)` 幂等取最大值，跨日累加；旧键 `feature_use:name:` 与 2.4.0 起带 `YYYYMMDD` 的键在读取时归一，不改写历史行。
- 任务结果只匹配真正发送过 `first_send` 的安装与不早于发送日的 UTC 日期。

## 2. Schema 兼容性

- **数据库 schema 不变**：仍为 `schema_migrations` 版本 3（`events` 复合主键 `(install_id, event_key, day)` + `daily_active` 的 `hardware_arch` / `process_arch` / `translation` 列）。
- **线上协议不变**：`SCHEMA_VERSION = 1`，`PRIVACY_VERSION = '2026-12-17'`；客户端请求与响应字段没有新增或删除，旧客户端（2.1.1、2.4.0）上报的批次继续被接受。
- **响应新增字段**：`/api/dashboard/v1/analytics` 返回体新增 `metrics`、`coverage`，旧 Dashboard 构建会忽略未知字段；旧服务端被新 Dashboard 访问时两个字段为 `undefined`，界面显示「—」。
- **Dashboard 构建**：`npm --prefix dashboard run build` 产物为静态资源，需与新版服务端一起部署。

## 3. 数据迁移

无需数据库迁移。

- 若从 2.4.0 服务端升级：直接部署新代码即可，`schema_migrations` 不会新增行。
- 若从更早的 schema 2 服务端升级：`store.ts` 的迁移 3 为 `ALTER TABLE daily_active ADD COLUMN ...`，重复执行由 `schema_migrations` 记录保护，已存在时跳过。
- 旧客户端（2.1.1）没有原生架构事实：`hardware_arch` / `process_arch` / `translation` 为 `NULL`，读取时归入 `unknown`，不会被误读为 Intel；`coverage.byVersion` 中这些版本的覆盖率如实显示 0，而不是「未使用」。

## 4. 历史数据一致性

- 历史行不做任何回写；去重与旧键归一只发生在读取路径。
- `repeatTaskInstalls7d`：过去 7 个 UTC 日期中，至少 2 天有 `task_done` 的去重安装数（与 `activation.repeatTaskInstalls7d` 一致）。
- 无法从历史数据恢复的指标在 `metrics` 中显式为 `null` 并给出原因：
  - `firstSuccessfulTaskLatencySeconds`：日聚合没有时间戳，无法计算首次发送到首次完成任务的耗时。
  - `remoteTaskSuccessRate`：只有成功的远程任务事件 `remote_task_ok`，没有远程任务尝试/失败事件。
- `engineStartupSuccessRate` 的分子是上报 `engine_start_ok` 的安装数，分母是上报 `engine_start_ok` 或 `error_engine_start` 的安装数；没有错误上报的成功启动与「缺失遥测」无法区分，已在 `note` 中写明。
- `updateReach` 的分子窗口为近 90 天（检测到更新），分母为近 30 天活跃安装，窗口不同已写明。
- 每个指标带 `sufficient`：样本不足或口径不成立时为 `false`，Dashboard 显示「样本不足 / 不可计算」。

## 5. 测试

```bash
cd services/insights
npm ci
npm run typecheck
npm test           # node --test test/*.test.ts，共 24 个测试全部通过
npm --prefix dashboard run build
```

本次在 macOS 27.3 / Node v26.10.0 上实测：`npm run typecheck` 通过；`npm test` 24 passed；`npm --prefix dashboard run build` 成功（`tsc --noEmit && vite build`）。

## 6. 部署说明（需人工执行，本次未执行）

1. 在目标服务器上使用与生产一致的 Node 版本（`node:sqlite` 需要 Node 22.5+）。
2. 备份数据库：`sqlite3 <db> ".backup <db>.pre-2.4.1.bak"`。
3. 构建服务端与 Dashboard：`npm ci && npm run build`、`npm --prefix dashboard run build`（或沿用仓库内 `ops/insights` 的打包脚本思路，但本次未合入 `.pyz` 二进制）。
4. 重启 `dsh-insights.service`，确认 `GET /api/insights/v1/health` 返回 `ok: true` 且 `schema: 3`。
5. 登录 Dashboard，确认「关键指标」「遥测覆盖率」正常渲染，Copy for AI 包含 `metrics`、`coverage`。
6. 观察 `ingest_daily.rejected` 无新增异常。

## 7. 回滚方案

- 本次没有 schema 变更，回滚只需重新部署 2.4.0 服务端与对应 Dashboard 静态资源。
- 若已按 §6.2 备份数据库，可保留备份；正常情况下无需恢复数据库。
- 回滚后新字段 `metrics`、`coverage` 消失，不影响旧 Dashboard。

## 8. 未做与限制

- 未触碰生产服务器、生产数据库或线上 Dashboard；未创建、修改或删除任何生产数据。
- `ops/insights/*` 分支中的 `.pyz` 部署包未合入本分支（它们是带守卫的部署脚本打包产物，不属于源码修复）。
