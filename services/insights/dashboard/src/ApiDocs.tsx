import type { ApiScope } from './api';
import { ENDPOINTS, ERROR_CODES, SCOPE_LABELS } from './apiMeta';
import { CopyButton, Icon } from './Share';

const SCOPES: ApiScope[] = [
  'summary:read',
  'trends:read',
  'versions:read',
  'platforms:read',
  'features:read',
  'retention:read',
  'stability:read',
  'updates:read',
  'activation:read',
  'models:read',
  'geo:read',
  'ingestion:read',
];

export default function ApiDocs() {
  const base = typeof window === 'undefined' ? 'https://insights.example' : window.location.origin;
  const apiBase = `${base}/api/v1`;
  const curl = `curl -sS \\
  -H "Authorization: Bearer $DSH_INSIGHTS_API_KEY" \\
  "${apiBase}/agent/context?mode=compact&days=30"`;
  const python = `import json, os, urllib.request

base = os.environ.get("DSH_INSIGHTS_BASE_URL", "${base}")
key = os.environ["DSH_INSIGHTS_API_KEY"]  # 通过环境变量提供，不要写死在代码里
req = urllib.request.Request(
    base + "/api/v1/agent/context?mode=compact&days=30",
    headers={"Authorization": "Bearer " + key},
)
with urllib.request.urlopen(req) as resp:
    payload = json.load(resp)
print(json.dumps(payload["data"]["kpis"], ensure_ascii=False, indent=2))`;
  const javascript = `// Node.js 18+ / 现代浏览器；密钥从环境变量读取
const base = process.env.DSH_INSIGHTS_BASE_URL ?? "${base}";
const res = await fetch(\`\${base}/api/v1/agent/context?mode=compact&days=30\`, {
  headers: { Authorization: \`Bearer \${process.env.DSH_INSIGHTS_API_KEY}\` },
});
if (!res.ok) throw new Error(\`HTTP \${res.status}: \${(await res.json()).error?.code}\`);
const { data, completeness, definitions } = await res.json();
console.log(data.kpis, completeness, definitions.unit);`;
  const agentInstructions = `你是 DSH Go Mac 的数据分析助手。请使用 DSH Insights 只读 API 获取匿名汇总数据后进行分析。

基础地址：${apiBase}
认证：请求头 Authorization: Bearer <API_KEY>。密钥由用户在环境变量 DSH_INSIGHTS_API_KEY 中提供，不要写入代码、日志或对话记录，也不要通过查询字符串传递。
推荐入口：GET /api/v1/agent/context?mode=compact&days=30（低 token 消耗）；需要完整数据时使用 mode=full。
其他接口：/summary /overview /trends?days=7|14|30|90 /versions /platforms /features /retention /stability /updates /activation /models /geo /ingestion /compare?period=7d|14d|30d /me。
每个响应包含 apiVersion、schemaVersion、generatedAt、asOfDay、completeness、definitions 与 data。
分析前请先阅读 limitations 与 completeness：统计单位是已授权安装实例，不能推断自然人或下载量；今天（UTC）数据可能不完整；DAU/WAU/MAU 是滚动去重，不能由每日 DAU 相加；未知错误次数不等于崩溃次数；旧版客户端可能缺失任务结果事件；样本不足（sufficientData=false）时不要下结论；null 表示不可计算，不是 0。异常信号只是统计相关性，不是已确认的根因。
密钥权限不足时接口返回 403，请只使用密钥实际拥有的 scopes 对应接口。`;

  return (
    <div>
      <div className="section-head">
        <h2>API 文档</h2>
        <span className="sub">
          只读 REST API v1 · OpenAPI 描述文件：<a href="/dashboard/openapi.yaml" target="_blank" rel="noreferrer">/dashboard/openapi.yaml</a>
        </span>
      </div>

      <section className="section">
        <div className="section-head">
          <h3>快速复制</h3>
          <span className="sub">示例中的密钥统一使用环境变量 / 占位符，不会嵌入真实密钥</span>
        </div>
        <div className="row-actions">
          <CopyButton text={apiBase} label="Copy Agent API URL" doneLabel="已复制地址" className="btn" title={apiBase} />
          <CopyButton text={curl} label="Copy cURL Example" doneLabel="已复制 cURL" className="btn" />
          <CopyButton text={agentInstructions} label="Copy Agent Instructions" doneLabel="已复制说明" className="btn" />
        </div>
      </section>

      <section className="section">
        <div className="section-head">
          <h3>基础信息</h3>
        </div>
        <div className="table-wrap">
          <table>
            <tbody>
              <tr>
                <td>基础地址</td>
                <td>
                  <code>{apiBase}</code>
                </td>
              </tr>
              <tr>
                <td>鉴权方式</td>
                <td>
                  <code>Authorization: Bearer &lt;API_KEY&gt;</code>（不接受查询字符串中的密钥；管理员 Cookie 不能访问 /api/v1）
                </td>
              </tr>
              <tr>
                <td>密钥格式</td>
                <td>
                  <code>dshi_live_&lt;public_id&gt;_&lt;secret&gt;</code>；在「API 密钥」页面创建，完整密钥只显示一次
                </td>
              </tr>
              <tr>
                <td>请求方法</td>
                <td>仅 GET（只读）；其他方法返回 405</td>
              </tr>
              <tr>
                <td>限流</td>
                <td>每个密钥默认 30 次/分钟（创建时可设为 1–600）；超限返回 429 与 Retry-After、X-RateLimit-Limit / Remaining；无效鉴权按来源哈希限流（默认 60 次/分钟）</td>
              </tr>
              <tr>
                <td>查询参数</td>
                <td>
                  <code>days</code> 仅支持 7 / 14 / 30 / 90（默认 30）；<code>mode</code> 仅 compact / full（默认 compact）；<code>period</code> 仅 7d / 14d / 30d（默认 7d）；其余参数返回 400
                </td>
              </tr>
              <tr>
                <td>缓存</td>
                <td>所有响应 <code>Cache-Control: no-store</code>，时间为 UTC ISO 8601</td>
              </tr>
              <tr>
                <td>返回结构</td>
                <td>
                  <code>{'{ ok, apiVersion: "v1", schemaVersion: 1, generatedAt, asOfDay, utcDay, rangeDays, data, completeness, definitions }'}</code>
                  ；错误为 <code>{'{ ok: false, error: { code, message } }'}</code>
                </td>
              </tr>
              <tr>
                <td>隐私边界</td>
                <td>仅返回匿名聚合；不提供逐安装查询、按 installation ID 过滤、原始事件或聊天内容；地区小样本继续合并抑制；不开放跨域</td>
              </tr>
            </tbody>
          </table>
        </div>
      </section>

      <section className="section">
        <div className="section-head">
          <h3>权限范围（Scopes）</h3>
          <span className="sub">聚合接口（overview / compare / agent/context）按密钥实际权限过滤，不会绕过单项权限</span>
        </div>
        <div className="table-wrap">
          <table>
            <thead>
              <tr>
                <th>Scope</th>
                <th>说明</th>
              </tr>
            </thead>
            <tbody>
              {SCOPES.map((scope) => (
                <tr key={scope}>
                  <td>
                    <code>{scope}</code>
                  </td>
                  <td>{SCOPE_LABELS[scope]}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      </section>

      <section className="section">
        <div className="section-head">
          <h3>Endpoints</h3>
          <span className="sub">共 {ENDPOINTS.length} 个只读接口</span>
        </div>
        <div className="table-wrap">
          <table>
            <thead>
              <tr>
                <th>方法</th>
                <th>路径</th>
                <th>所需权限</th>
                <th>查询参数</th>
                <th>说明</th>
              </tr>
            </thead>
            <tbody>
              {ENDPOINTS.map((endpoint) => (
                <tr key={endpoint.path}>
                  <td>{endpoint.method}</td>
                  <td>
                    <code>{endpoint.path}</code>
                  </td>
                  <td>
                    <code>{endpoint.scope}</code>
                  </td>
                  <td>
                    <code>{endpoint.params}</code>
                  </td>
                  <td>{endpoint.description}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      </section>

      <section className="section">
        <div className="section-head">
          <h3>错误码</h3>
          <span className="sub">错误响应不包含堆栈、服务器路径或数据库结构</span>
        </div>
        <div className="table-wrap">
          <table>
            <thead>
              <tr>
                <th>HTTP</th>
                <th>含义</th>
              </tr>
            </thead>
            <tbody>
              {ERROR_CODES.map(([status, text]) => (
                <tr key={status}>
                  <td>{status}</td>
                  <td>{text}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      </section>

      <section className="section">
        <div className="section-head">
          <h3>Agent Context 示例</h3>
          <span className="sub">compact 低 token；full 返回全部匿名汇总（kpis / trends / versions / platforms / geo / models / features / activation / updateFunnel / retention / weightedRetention / stability / ingestion / coverage / metrics / comparison / anomalies / limitations）</span>
        </div>
        <div className="code-block">
          <div className="code-head">
            <span>cURL</span>
            <CopyButton text={curl} label="复制" doneLabel="已复制" className="btn small" />
          </div>
          <pre>{curl}</pre>
        </div>
        <div className="code-block">
          <div className="code-head">
            <span>Python 3</span>
            <CopyButton text={python} label="复制" doneLabel="已复制" className="btn small" />
          </div>
          <pre>{python}</pre>
        </div>
        <div className="code-block">
          <div className="code-head">
            <span>JavaScript</span>
            <CopyButton text={javascript} label="复制" doneLabel="已复制" className="btn small" />
          </div>
          <pre>{javascript}</pre>
        </div>
      </section>

      <section className="section">
        <div className="section-head">
          <h3>AI Agent 使用说明</h3>
          <span className="sub">可直接复制到 ChatGPT / Claude / 自动化脚本的系统提示中</span>
        </div>
        <div className="code-block">
          <div className="code-head">
            <span>Agent Instructions</span>
            <CopyButton text={agentInstructions} label="复制" doneLabel="已复制" className="btn small" />
          </div>
          <pre>{agentInstructions}</pre>
        </div>
        <p className="sub" style={{ marginTop: 10 }}>
          <Icon name="docs" /> 该接口只读取服务端已有聚合，不会调用任何外部 AI 模型。
        </p>
      </section>

      <section className="section">
        <div className="section-head">
          <h3>API Key 管理说明</h3>
        </div>
        <ul className="doc-list">
          <li>在侧边栏「API 密钥」页面创建：填写名称、可选用途说明、权限范围（或快捷模板）、有效期（默认 90 天，可选 7/30/90/180/365 天或自定义到期时间）与请求频率限制（默认 30 次/分钟）。</li>
          <li>完整密钥只在创建或轮换成功时显示一次，可一键复制或显示/隐藏；关闭弹窗后无法再次查看。浏览器不写入 LocalStorage、SessionStorage 或 URL。</li>
          <li>列表支持编辑名称/说明/权限/限流、临时停用与重新启用、撤销（立即生效）、轮换（旧密钥立即失效，新密钥只显示一次）、删除已撤销密钥。</li>
          <li>所有管理操作需要已登录管理员会话，使用同源 SameSite=Strict Cookie 与 JSON Content-Type 校验；普通 API Key 无法访问任何管理接口。</li>
          <li>服务端仅保存 public id、secret 摘要（可配合 <code>INSIGHTS_API_KEY_PEPPER</code> 环境变量）、脱敏前后缀与元数据；建议生产环境设置 pepper 并妥善保管，轮换 pepper 需重新创建密钥。</li>
          <li>审计仅记录 Key ID、Endpoint、HTTP 状态、UTC 时间与耗时，保留 30 天、最多 10,000 条；不记录 Authorization、查询字符串、请求内容或客户端 IP 画像。</li>
        </ul>
      </section>
    </div>
  );
}
