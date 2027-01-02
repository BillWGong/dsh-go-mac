import type { ApiScope } from './api';

export const SCOPE_LABELS: Record<ApiScope, string> = {
  'summary:read': '核心指标（DAU/WAU/MAU、累计与新增安装）',
  'trends:read': '活跃趋势与新增授权安装',
  'versions:read': '版本分布与最新版本信息',
  'platforms:read': 'macOS、架构、转译与运行时分布',
  'features:read': '功能使用与遥测覆盖率',
  'retention:read': 'D1/D7/D30 留存与加权留存',
  'stability:read': '错误类别、诊断代码、异常退出、稳定率',
  'updates:read': '更新漏斗与更新指标',
  'activation:read': '激活漏斗与任务结果',
  'models:read': '模型类别偏好',
  'geo:read': '地区分布（小样本抑制）',
  'ingestion:read': '数据接收窗口与累计',
};

export const TEMPLATE_LABELS: Record<string, string> = {
  'ai-agent': 'AI Agent — 完整匿名汇总只读',
  growth: 'Growth Analytics — 增长与留存',
  stability: 'Stability Monitor — 稳定性与异常',
  custom: 'Custom — 自定义',
};

export const STATUS_LABELS: Record<string, string> = {
  active: '活跃',
  disabled: '已停用',
  expired: '已过期',
  revoked: '已撤销',
};

export const ENDPOINTS: { method: string; path: string; scope: string; params: string; description: string }[] = [
  { method: 'GET', path: '/api/v1/summary', scope: 'summary:read', params: 'days', description: '核心 KPI 与统计口径说明' },
  { method: 'GET', path: '/api/v1/overview', scope: 'summary:read', params: 'days', description: 'KPI + 近 7 日趋势 / 主要版本 / 稳定性摘要（按密钥权限附加）' },
  { method: 'GET', path: '/api/v1/trends', scope: 'trends:read', params: 'days', description: '每日 DAU / WAU / MAU 与新增安装' },
  { method: 'GET', path: '/api/v1/versions', scope: 'versions:read', params: 'days', description: '版本分布；RC 标记为 prerelease，不当作最新正式版' },
  { method: 'GET', path: '/api/v1/platforms', scope: 'platforms:read', params: 'days', description: 'macOS、进程/硬件架构、转译、运行时' },
  { method: 'GET', path: '/api/v1/features', scope: 'features:read', params: 'days', description: '功能使用与遥测覆盖率' },
  { method: 'GET', path: '/api/v1/retention', scope: 'retention:read', params: 'days', description: '分组留存与加权留存' },
  { method: 'GET', path: '/api/v1/stability', scope: 'stability:read', params: 'days', description: '错误类别、诊断代码、异常退出、无异常退出占比' },
  { method: 'GET', path: '/api/v1/updates', scope: 'updates:read', params: 'days', description: '更新漏斗与采用率 / 触达率' },
  { method: 'GET', path: '/api/v1/activation', scope: 'activation:read', params: 'days', description: '激活漏斗、任务结果与相关指标' },
  { method: 'GET', path: '/api/v1/models', scope: 'models:read', params: 'days', description: '模型类别偏好' },
  { method: 'GET', path: '/api/v1/geo', scope: 'geo:read', params: 'days', description: '地区分布（低于阈值的样本合并抑制）' },
  { method: 'GET', path: '/api/v1/ingestion', scope: 'ingestion:read', params: 'days', description: '接收窗口（近 14 天）与累计（lifetime*）' },
  { method: 'GET', path: '/api/v1/compare', scope: '任一数据权限', params: 'period=7d|14d|30d', description: '完整 UTC 日周期对比 + 规则式异常信号（按权限过滤）' },
  { method: 'GET', path: '/api/v1/agent/context', scope: '按密钥权限过滤', params: 'mode=compact|full, days', description: '面向 AI Agent 的上下文（默认 compact）' },
  { method: 'GET', path: '/api/v1/me', scope: '任意有效密钥', params: '—', description: '当前密钥名称、脱敏标识、权限、到期时间与调用配额' },
];

export const ERROR_CODES: [string, string][] = [
  ['400', 'invalid_request — 参数不在白名单、days/period/mode 非法或密钥出现在查询字符串'],
  ['401', 'unauthorized — 缺少或无效的 API Key（含停用、过期、已撤销）'],
  ['403', 'insufficient_scope — 密钥缺少该接口所需权限'],
  ['404', 'not_found — 未知接口'],
  ['405', 'method_not_allowed — 只支持 GET'],
  ['429', 'rate_limited — 超出每分钟请求限制，响应含 Retry-After'],
  ['500', 'internal_error — 内部错误（不泄露堆栈、路径或数据库结构）'],
];

export const EXPIRY_PRESETS: { value: string; label: string }[] = [
  { value: '7', label: '7 天' },
  { value: '30', label: '30 天' },
  { value: '90', label: '90 天（默认）' },
  { value: '180', label: '180 天' },
  { value: '365', label: '365 天' },
  { value: 'custom', label: '自定义到期时间' },
];
