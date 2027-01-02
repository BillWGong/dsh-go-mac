import { useCallback, useEffect, useState } from 'react';
import { AuthError, fetchApiUsage, type ApiUsagePayload } from './api';
import { STATUS_LABELS } from './apiMeta';
import { Stat } from './charts';
import { Icon } from './Share';

function fmt(ms: number | null): string {
  if (!ms) return '—';
  return new Date(ms).toLocaleString('zh-CN', { hour12: false });
}

function pct(value: number | null): string {
  if (value === null) return '—';
  return `${(value * 100).toFixed(1)}%`;
}

export default function ApiUsage({ onSignedOut }: { onSignedOut: () => void }) {
  const [data, setData] = useState<ApiUsagePayload | null>(null);
  const [error, setError] = useState<string | null>(null);
  const [loading, setLoading] = useState(false);

  const load = useCallback(async () => {
    setLoading(true);
    try {
      setData(await fetchApiUsage());
      setError(null);
    } catch (err) {
      if (err instanceof AuthError) onSignedOut();
      else setError('加载 API 使用统计失败，请稍后重试。');
    } finally {
      setLoading(false);
    }
  }, [onSignedOut]);

  useEffect(() => {
    void load();
    const timer = window.setInterval(() => {
      if (document.visibilityState === 'visible') void load();
    }, 60_000);
    return () => window.clearInterval(timer);
  }, [load]);

  if (!data) {
    return <div>{error ? <div className="banner">{error}</div> : <p className="muted">加载中…</p>}</div>;
  }

  return (
    <div>
      <div className="section-head">
        <h2>API 使用统计</h2>
        <div className="controls">
          <button className="btn refresh" aria-label="刷新" disabled={loading} onClick={() => void load()}>
            <Icon name="refresh" />
          </button>
        </div>
      </div>
      <div className="meta">
        统计日 {data.today} UTC · 审计记录仅保留 Key ID / Endpoint / HTTP 状态 / UTC 时间 / 耗时 · 保留 {data.auditRetentionDays} 天（最多 {data.auditMaxRows.toLocaleString()} 条）
      </div>
      {error ? <div className="banner">{error}</div> : null}

      <div className="stats" style={{ marginTop: 14 }}>
        <Stat label="今日调用" value={data.callsToday} />
        <Stat label="近 7 天调用" value={data.calls7d} />
        <Stat label="近 30 天调用" value={data.calls30d} />
        <Stat label="成功率（近 30 天）" value={pct(data.successRate30d)} />
      </div>
      <div className="digest" style={{ marginTop: 0 }}>
        <Stat label="活跃密钥" value={data.activeKeys} />
        <Stat label="已撤销密钥" value={data.revokedKeys} />
        <Stat label="即将过期（7 天内）" value={data.expiringSoonKeys} />
        <Stat label="429 限流次数（近 30 天）" value={data.rateLimited30d} />
        <Stat label="无效鉴权（近 30 天）" value={data.invalidAuth30d} />
      </div>

      <section className="section">
        <div className="section-head">
          <h2>各 Endpoint 调用</h2>
          <span className="sub">近 30 天 · 无效鉴权计入 invalid 行</span>
        </div>
        {data.byEndpoint.length === 0 ? (
          <p className="empty">暂无 API 调用记录</p>
        ) : (
          <div className="table-wrap">
            <table>
              <thead>
                <tr>
                  <th>Endpoint</th>
                  <th>调用次数</th>
                  <th>错误数</th>
                  <th>429 次数</th>
                  <th>平均耗时</th>
                </tr>
              </thead>
              <tbody>
                {data.byEndpoint.map((row) => (
                  <tr key={row.endpoint}>
                    <td>
                      <code>{row.endpoint}</code>
                    </td>
                    <td>{row.requests.toLocaleString()}</td>
                    <td>{row.errors.toLocaleString()}</td>
                    <td>{row.rateLimited.toLocaleString()}</td>
                    <td>{row.avgDurationMs} ms</td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        )}
      </section>

      <section className="section">
        <div className="section-head">
          <h2>每个密钥调用</h2>
          <span className="sub">近 30 天 · 含已撤销与已过期密钥</span>
        </div>
        {data.byKey.length === 0 ? (
          <p className="empty">暂无密钥</p>
        ) : (
          <div className="table-wrap">
            <table>
              <thead>
                <tr>
                  <th>名称</th>
                  <th>脱敏密钥</th>
                  <th>状态</th>
                  <th>近 30 天调用</th>
                  <th>错误数</th>
                  <th>限流次数</th>
                  <th>最近调用</th>
                  <th>累计调用</th>
                  <th>到期时间</th>
                </tr>
              </thead>
              <tbody>
                {data.byKey.map((row) => (
                  <tr key={row.id}>
                    <td>{row.name}</td>
                    <td>
                      <code>{row.masked}</code>
                    </td>
                    <td>
                      <span className={`badge ${row.status}`}>{STATUS_LABELS[row.status] ?? row.status}</span>
                    </td>
                    <td>{row.requests30d.toLocaleString()}</td>
                    <td>{row.errors30d.toLocaleString()}</td>
                    <td>{row.rateLimited30d.toLocaleString()}</td>
                    <td>{fmt(row.lastUsedAt)}</td>
                    <td>{row.requestCount.toLocaleString()}</td>
                    <td>{fmt(row.expiresAt)}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        )}
      </section>

      <section className="section">
        <div className="section-head">
          <h2>最近调用记录</h2>
          <span className="sub">最近 50 条 · 仅审计必要字段，不记录 Authorization、查询字符串或客户端 IP</span>
        </div>
        {data.recentCalls.length === 0 ? (
          <p className="empty">暂无调用记录</p>
        ) : (
          <div className="table-wrap">
            <table>
              <thead>
                <tr>
                  <th>时间（本地）</th>
                  <th>密钥</th>
                  <th>Endpoint</th>
                  <th>HTTP 状态</th>
                  <th>耗时</th>
                </tr>
              </thead>
              <tbody>
                {data.recentCalls.map((row, index) => (
                  <tr key={`${row.at}-${index}`}>
                    <td>{fmt(row.at)}</td>
                    <td>{row.keyName ?? (row.keyId === 'invalid' ? '无效鉴权' : row.keyId)}</td>
                    <td>
                      <code>{row.endpoint}</code>
                    </td>
                    <td>{row.status}</td>
                    <td>{row.durationMs} ms</td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        )}
      </section>
    </div>
  );
}
