import { useCallback, useEffect, useMemo, useState } from 'react';
import {
  AuthError,
  fetchAnalytics,
  getSession,
  login,
  logout,
  type Analytics,
  type RetentionWindow,
} from './api';
import { BarList, LineChart, Sparkbars, Stat } from './charts';

const SECTIONS = [
  ['overview', '概览'],
  ['trends', '活跃趋势'],
  ['versions', '版本分布'],
  ['geo', '地区分布'],
  ['models', '模型偏好'],
  ['features', '功能使用'],
  ['activation', '激活漏斗'],
  ['updates', '更新漏斗'],
  ['retention', '留存'],
  ['stability', '稳定性'],
  ['ingestion', '接收状态'],
] as const;

const RANGES = [7, 30, 90] as const;

function pct(value: number | null | undefined): string {
  if (value === null || value === undefined) return '—';
  return `${(value * 100).toFixed(1)}%`;
}

function fmtTime(ms: number | null | undefined): string {
  if (!ms) return '—';
  return new Date(ms).toLocaleString('zh-CN', { hour12: false });
}

function retentionCell(w: RetentionWindow): string {
  if (w.pending) return `观察中（样本 ${w.eligible}）`;
  if (w.retained === null || w.rate === null) return '—';
  return `${(w.rate * 100).toFixed(1)}% (${w.retained}/${w.eligible})`;
}

function useTheme(): [string, () => void] {
  const initial = useMemo(() => {
    const saved = localStorage.getItem('dsh-insights-theme');
    if (saved === 'light' || saved === 'dark') return saved;
    return window.matchMedia('(prefers-color-scheme: light)').matches ? 'light' : 'dark';
  }, []);
  const [theme, setTheme] = useState(initial);
  useEffect(() => {
    document.documentElement.dataset.theme = theme;
    localStorage.setItem('dsh-insights-theme', theme);
  }, [theme]);
  return [theme, () => setTheme((t) => (t === 'dark' ? 'light' : 'dark'))];
}

function LoginView({ onDone }: { onDone: () => void }) {
  const [username, setUsername] = useState('');
  const [password, setPassword] = useState('');
  const [error, setError] = useState<string | null>(null);
  const [busy, setBusy] = useState(false);

  async function submit(event: React.FormEvent) {
    event.preventDefault();
    if (busy) return;
    setBusy(true);
    setError(null);
    try {
      const result = await login(username.trim(), password);
      if (result.ok) onDone();
      else setError(result.error ?? '登录失败');
    } catch {
      setError('无法连接服务，请稍后再试。');
    } finally {
      setBusy(false);
    }
  }

  return (
    <div className="login-wrap">
      <form className="login-card" onSubmit={submit}>
        <h1>DSH Insights</h1>
        <p>DSH Go Mac 独立产品分析后台 · 仅授权管理员可访问</p>
        <label className="field">
          <span>管理员账号</span>
          <input value={username} onChange={(e) => setUsername(e.target.value)} autoComplete="username" autoFocus required />
        </label>
        <label className="field">
          <span>密码</span>
          <input
            type="password"
            value={password}
            onChange={(e) => setPassword(e.target.value)}
            autoComplete="current-password"
            required
          />
        </label>
        {error ? <div className="error">{error}</div> : null}
        <button className="btn primary" type="submit" disabled={busy}>
          {busy ? '登录中…' : '登录'}
        </button>
      </form>
    </div>
  );
}

function Dashboard({ onSignedOut }: { onSignedOut: () => void }) {
  const [theme, toggleTheme] = useTheme();
  const [days, setDays] = useState<number>(30);
  const [data, setData] = useState<Analytics | null>(null);
  const [error, setError] = useState<string | null>(null);
  const [loading, setLoading] = useState(false);

  const load = useCallback(async () => {
    setLoading(true);
    try {
      const next = await fetchAnalytics(days);
      setData(next);
      setError(null);
    } catch (err) {
      if (err instanceof AuthError) {
        onSignedOut();
        return;
      }
      setError('加载失败：服务暂时不可用，稍后自动重试。');
    } finally {
      setLoading(false);
    }
  }, [days, onSignedOut]);

  useEffect(() => {
    void load();
    const timer = window.setInterval(() => {
      if (document.visibilityState === 'visible') void load();
    }, 60_000);
    return () => window.clearInterval(timer);
  }, [load]);

  async function signOut() {
    await logout();
    onSignedOut();
  }

  if (!data) {
    return (
      <div className="main">
        <div className="topbar">
          <h1>DSH Insights</h1>
          <button className="btn ghost" onClick={toggleTheme}>
            {theme === 'dark' ? '浅色' : '深色'}
          </button>
        </div>
        {error ? <div className="banner">{error}</div> : <p className="muted">{loading ? '加载中…' : '暂无数据'}</p>}
      </div>
    );
  }

  const { kpis, trends, versions, platforms, geo, models, features, activation, updateFunnel, retention, stability, ingestion } =
    data;
  const labels = trends.map((t) => t.day);

  return (
    <div className="layout">
      <aside className="sidebar">
        <div className="brand">
          <strong>DSH Insights</strong>
          <span>DSH Go Mac 产品分析</span>
        </div>
        <nav className="nav">
          {SECTIONS.map(([id, label]) => (
            <a key={id} href={`#${id}`}>
              {label}
            </a>
          ))}
        </nav>
        <div className="sidebar-foot">
          <span>UTC 日 · 已授权安装实例</span>
          <button className="btn ghost" onClick={toggleTheme}>
            {theme === 'dark' ? '浅色模式' : '深色模式'}
          </button>
          <button className="btn ghost" onClick={signOut}>
            退出登录
          </button>
        </div>
      </aside>
      <main className="main">
        <div className="topbar">
          <div>
            <h1>DSH Insights</h1>
            <div className="meta">
              数据截至 {data.asOfDay} · 生成于 {new Date(data.generatedAt).toLocaleTimeString('zh-CN', { hour12: false })}
              {loading ? ' · 刷新中…' : ''}
            </div>
          </div>
          <div className="controls">
            <div className="segmented" role="group" aria-label="时间范围">
              {RANGES.map((range) => (
                <button key={range} className={range === days ? 'active' : ''} onClick={() => setDays(range)}>
                  {range} 天
                </button>
              ))}
            </div>
            <button className="btn" onClick={() => void load()}>
              刷新
            </button>
          </div>
        </div>
        {error ? <div className="banner">{error}</div> : null}
        <div className="banner">{data.note} 未登录访问会被拒绝；不提供逐个安装实例的画像查询。</div>

        <section id="overview" className="section">
          <div className="section-head">
            <h2>概览</h2>
            <span className="sub">滚动去重 · 授权安装实例</span>
          </div>
          <div className="stats">
            <Stat label="DAU" value={kpis.dau} sub={`截至 ${data.asOfDay}`} />
            <Stat label="WAU（7 日去重）" value={kpis.wau} />
            <Stat label="MAU（30 日去重）" value={kpis.mau} />
            <Stat label="30 日活跃安装" value={kpis.activeInstalls} />
            <Stat label="累计授权安装" value={kpis.installsTotal} sub={`近 30 日新增 ${kpis.newInstalls30d}`} />
            <Stat
              label="最新版采用率"
              value={pct(kpis.latestVersionAdoption)}
              sub={kpis.latestVersion ? `${kpis.latestVersion} · ${kpis.latestVersionInstalls} 台` : '—'}
            />
            <Stat label="崩溃自由度" value={pct(kpis.crashFreeRate)} sub="近 30 日异常退出安装占比" />
            <Stat label="最近接收" value={fmtTime(kpis.lastBatchAt)} />
          </div>
          <LineChart
            labels={labels}
            series={[
              { label: 'DAU', color: 'var(--chart-a)', values: trends.map((t) => t.dau) },
              { label: 'WAU', color: 'var(--chart-b)', values: trends.map((t) => t.wau) },
              { label: 'MAU', color: 'var(--chart-c)', values: trends.map((t) => t.mau) },
            ]}
          />
          <div className="legend">
            <span><i style={{ background: 'var(--chart-a)' }} />DAU</span>
            <span><i style={{ background: 'var(--chart-b)' }} />WAU</span>
            <span><i style={{ background: 'var(--chart-c)' }} />MAU</span>
          </div>
        </section>

        <section id="trends" className="section">
          <div className="section-head">
            <h2>活跃趋势</h2>
            <span className="sub">近 {data.rangeDays} 天 · 每日活跃与新增授权</span>
          </div>
          <LineChart
            labels={labels}
            height={220}
            series={[
              { label: 'DAU', color: 'var(--chart-a)', values: trends.map((t) => t.dau) },
              { label: '新增授权安装', color: 'var(--chart-b)', values: trends.map((t) => t.newInstalls) },
            ]}
          />
          <div className="legend">
            <span><i style={{ background: 'var(--chart-a)' }} />每日活跃安装（DAU）</span>
            <span><i style={{ background: 'var(--chart-b)' }} />当日首次授权活跃安装</span>
          </div>
        </section>

        <section id="versions" className="section">
          <div className="section-head">
            <h2>版本分布</h2>
            <span className="sub">近 30 日每台安装最后上报的版本</span>
          </div>
          <div className="grid-2">
            <div>
              <BarList
                items={versions.map((v) => ({
                  label: v.version,
                  value: v.installs,
                  hint: pct(v.share),
                  accent: v.isLatest,
                }))}
              />
            </div>
            <div className="grid-2">
              <div>
                <div className="sub" style={{ marginBottom: 8 }}>macOS 大版本</div>
                <BarList items={platforms.macos.map((p) => ({ label: `macOS ${p.name}`, value: p.installs, hint: pct(p.share) }))} />
              </div>
              <div>
                <div className="sub" style={{ marginBottom: 8 }}>CPU 架构（进程，旧客户端口径）</div>
                <BarList items={platforms.arch.map((p) => ({ label: p.name, value: p.installs, hint: pct(p.share) }))} />
              </div>
            </div>
          </div>
          <div className="grid-2" style={{ marginTop: 16 }}>
            <div>
              <div className="sub" style={{ marginBottom: 8 }}>硬件架构（原生检测，历史未上报记 unknown）</div>
              <BarList
                items={(platforms.hardware_arch ?? []).map((p) => ({ label: p.name, value: p.installs, hint: pct(p.share) }))}
              />
            </div>
            <div>
              <div className="sub" style={{ marginBottom: 8 }}>运行环境</div>
              <BarList
                items={(platforms.runtime ?? []).map((p) => ({ label: p.name, value: p.installs, hint: pct(p.share) }))}
              />
            </div>
            <div>
              <div className="sub" style={{ marginBottom: 8 }}>转译状态</div>
              <BarList
                items={(platforms.translation ?? []).map((p) => ({ label: p.name, value: p.installs, hint: pct(p.share) }))}
              />
            </div>
          </div>
        </section>

        <section id="geo" className="section">
          <div className="section-head">
            <h2>地区分布</h2>
            <span className="sub">粗粒度国家/地区 · 样本小于 {geo.minSample} 已合并抑制</span>
          </div>
          <BarList
            items={geo.buckets.map((g) => ({
              label: g.suppressed ? '其他（小样本抑制）' : g.country,
              value: g.installs,
              hint: pct(g.share),
            }))}
            empty="暂无地理分布数据"
          />
        </section>

        <section id="models" className="section">
          <div className="section-head">
            <h2>模型偏好</h2>
            <span className="sub">内置白名单类别 · 近 30 日使用该类别模型的安装数</span>
          </div>
          <BarList
            items={models.map((m) => ({ label: m.model, value: m.installs, hint: pct(m.share) }))}
            empty="暂无模型偏好数据"
          />
        </section>

        <section id="features" className="section">
          <div className="section-head">
            <h2>功能使用</h2>
            <span className="sub">近 30 日 · 同日快照去重 · 首次事件按安装计一次</span>
          </div>
          {features.length === 0 ? (
            <p className="empty">暂无功能使用数据</p>
          ) : (
            <div className="table-wrap">
              <table>
                <thead>
                  <tr>
                    <th>功能</th>
                    <th>使用安装数</th>
                    <th>覆盖活跃安装</th>
                    <th>累计次数</th>
                  </tr>
                </thead>
                <tbody>
                  {features.map((f) => (
                    <tr key={f.feature}>
                      <td>{f.feature}</td>
                      <td>{f.installs.toLocaleString()}</td>
                      <td>{pct(f.share)}</td>
                      <td>{f.uses.toLocaleString()}</td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          )}
        </section>

        <section id="activation" className="section">
          <div className="section-head">
            <h2>激活漏斗与任务结果</h2>
            <span className="sub">匿名聚合 · 近 30 日 · 首次任务完成率、任务成功率与后续复用</span>
          </div>
          <div className="stats" style={{ marginBottom: 14 }}>
            <Stat label="发送后完成任务" value={pct(activation.firstTaskCompletionRate)}
              sub={activation.resultObservedInstalls
                ? `完成 ${activation.firstTaskCompletedInstalls} / 发送 ${activation.firstSendInstalls} 台，其中 ${activation.resultObservedInstalls} 台有结果上报`
                : '暂无对应任务结果，暂不计算'} />
            <Stat label="任务成功率" value={pct(activation.taskSuccessRate)}
              sub={`成功 ${activation.tasks.done} · 失败 ${activation.tasks.failed} · 取消 ${activation.tasks.cancelled}`} />
            <Stat label="首次发送后回访" value={pct(activation.revisitAfterFirstSendRate)}
              sub={`后续日期再次活跃 ${activation.revisitedInstalls} / ${activation.revisitEligibleInstalls} 台，排除今日首次发送`} />
            <Stat label="多日完成任务" value={activation.repeatTaskInstalls7d?.toLocaleString() ?? '—'}
              sub="近 7 个 UTC 日内，至少 2 天有成功任务的安装数" />
          </div>
          <p className="sub">仅统计已开启统计并成功上报的安装。旧版任务结果可能缺失。首次事件以统计窗口内可见记录为准，同日事件无法判断先后。</p>
          {activation.stages.length === 0 ? (
            <p className="empty">暂无激活数据</p>
          ) : (
            <div className="table-wrap">
              <table>
                <thead>
                  <tr>
                    <th>阶段</th>
                    <th>安装数</th>
                    <th>占累计安装</th>
                    <th>累计次数</th>
                  </tr>
                </thead>
                <tbody>
                  {activation.stages.map((s) => (
                    <tr key={s.stage}>
                      <td>{s.stage}</td>
                      <td>{s.installs.toLocaleString()}</td>
                      <td>{pct(s.share)}</td>
                      <td>{s.uses.toLocaleString()}</td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          )}
        </section>

        <section id="updates" className="section">
          <div className="section-head">
            <h2>更新漏斗</h2>
            <span className="sub">近 90 天 · 检测 → 提示展示 → 点击 → 新版本成功启动</span>
          </div>
          {updateFunnel.length === 0 ? (
            <p className="empty">暂无更新事件</p>
          ) : (
            <div className="table-wrap">
              <table>
                <thead>
                  <tr>
                    <th>目标版本</th>
                    <th>检测到</th>
                    <th>提示已展示</th>
                    <th>点击</th>
                    <th>已升级启动</th>
                    <th>升级启动数 / 检测数</th>
                  </tr>
                </thead>
                <tbody>
                  {updateFunnel.map((row) => (
                    <tr key={row.targetVersion}>
                      <td>{row.targetVersion}</td>
                      <td>{row.detected.toLocaleString()}</td>
                      <td>{row.noticeShown.toLocaleString()}</td>
                      <td>{row.clicked.toLocaleString()}</td>
                      <td>{row.upgraded.toLocaleString()}</td>
                      <td>{row.detected ? pct(row.conversion) : '—'}</td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          )}
          <p className="sub" style={{ marginTop: 10 }}>
            各阶段分别按安装实例去重，可能涉及不同实例。升级启动数包括手动更新后首次启动的上报。仅下载或打开 DMG 不计入升级。
          </p>
        </section>

        <section id="retention" className="section">
          <div className="section-head">
            <h2>Cohort Retention</h2>
            <span className="sub">按首次授权活跃日分组 · D1 / D7 / D30 精确日回访率</span>
          </div>
          {retention.length === 0 ? (
            <p className="empty">暂无留存队列</p>
          ) : (
            <div className="table-wrap">
              <table>
                <thead>
                  <tr>
                    <th>队列首日</th>
                    <th>样本安装数</th>
                    <th>D1</th>
                    <th>D7</th>
                    <th>D30</th>
                  </tr>
                </thead>
                <tbody>
                  {retention.map((row) => (
                    <tr key={row.cohortDay}>
                      <td>{row.cohortDay}</td>
                      <td>{row.cohortSize.toLocaleString()}</td>
                      <td>{retentionCell(row.d1)}</td>
                      <td>{retentionCell(row.d7)}</td>
                      <td>{retentionCell(row.d30)}</td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          )}
          <p className="sub" style={{ marginTop: 10 }}>
            未到观察期的队列标为「观察中」，不计入比率；留存描述的是授权安装实例的回访，不是自然人数。
          </p>
        </section>

        <section id="stability" className="section">
          <div className="section-head">
            <h2>稳定性</h2>
            <span className="sub">标准化错误类别 · 异常退出标志 · 近 30 日</span>
          </div>
          <div className="grid-2">
            <div>
              <div className="sub" style={{ marginBottom: 8 }}>错误类别</div>
              <BarList
                items={stability.errorCategories.map((e) => ({
                  label: e.category,
                  value: e.uses,
                  hint: `${e.installs} 台`,
                }))}
                empty="暂无错误类别上报"
              />
            </div>
            <div>
              <div className="sub" style={{ marginBottom: 8 }}>按版本（会话崩溃自由度）</div>
              {stability.byVersion.length === 0 ? (
                <p className="empty">暂无会话数据</p>
              ) : (
                <div className="table-wrap">
                  <table>
                    <thead>
                      <tr>
                        <th>版本</th>
                        <th>会话数（安装日）</th>
                        <th>异常退出会话（安装日）</th>
                        <th>会话稳定率</th>
                      </tr>
                    </thead>
                    <tbody>
                      {stability.byVersion.map((v) => (
                        <tr key={v.version}>
                          <td>{v.version || '未知'}</td>
                          <td>{v.sessions.toLocaleString()}</td>
                          <td>{v.abnormalSessions.toLocaleString()}</td>
                          <td>{pct(v.sessionCrashFreeRate)}</td>
                        </tr>
                      ))}
                    </tbody>
                  </table>
                </div>
              )}
            </div>
          </div>
        </section>

        <section id="ingestion" className="section">
          <div className="section-head">
            <h2>数据接收状态</h2>
            <span className="sub">近 14 天批次数 · 不保留原始 IP 与访问日志</span>
          </div>
          <Sparkbars values={ingestion.series.map((d) => d.batches)} labels={ingestion.series.map((d) => d.day)} />
          <div className="stats" style={{ marginTop: 14, marginBottom: 0 }}>
            <Stat label="最近接收" value={fmtTime(ingestion.lastBatchAt)} />
            <Stat label="今日活跃安装" value={ingestion.activeToday} />
            <Stat label="今日新增授权安装" value={ingestion.installsToday} />
            <Stat label="累计批次" value={ingestion.totalBatches} />
            <Stat label="累计事件点" value={ingestion.totalEvents} />
            <Stat label="拒绝请求" value={ingestion.rejectedBatches} />
          </div>
        </section>
      </main>
    </div>
  );
}

export default function App() {
  const [auth, setAuth] = useState<'checking' | 'in' | 'out'>('checking');

  useEffect(() => {
    getSession()
      .then((session) => setAuth(session.authenticated ? 'in' : 'out'))
      .catch(() => setAuth('out'));
  }, []);

  if (auth === 'checking') {
    return (
      <div className="login-wrap">
        <p className="muted">正在检查登录状态…</p>
      </div>
    );
  }
  if (auth === 'out') return <LoginView onDone={() => setAuth('in')} />;
  return <Dashboard onSignedOut={() => setAuth('out')} />;
}
