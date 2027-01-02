import { useCallback, useEffect, useMemo, useRef, useState } from 'react';
import { AuthError, fetchAnalytics, getSession, login, logout, type Analytics, type RetentionWindow } from './api';
import ApiDocs from './ApiDocs';
import ApiKeys from './ApiKeys';
import ApiUsage from './ApiUsage';
import { BarList, LineChart, Sparkbars, Stat } from './charts';

import { Icon, Share, retentionSummary } from './Share';

function Brand() {
  return (
    <div className="brand">
      <b aria-hidden="true">
        <i />
        <i />
        <i />
      </b>
      DSH Insights
    </div>
  );
}

const SECTIONS = [
  ['overview', '概览'],
  ['trends', '活跃趋势'],
  ['versions', '版本分布'],
  ['geo', '地区分布'],
  ['models', '模型偏好'],
  ['features', '功能使用'],
  ['activation', '激活漏斗'],
  ['metrics', '关键指标'],
  ['updates', '更新漏斗'],
  ['retention', '留存'],
  ['stability', '稳定性'],
  ['ingestion', '接收状态'],
] as const;

const RANGES = [7, 30, 90] as const;

const METRIC_ROWS: [keyof Analytics['metrics'], string][] = [
  ['firstTaskCompletionRate', '首次任务完成率'],
  ['taskSuccessRate', '任务成功率'],
  ['firstSuccessfulTaskLatencySeconds', '首次成功任务耗时'],
  ['repeatTaskInstalls7d', '7 日内多日完成任务安装数'],
  ['engineStartupSuccessRate', '引擎启动成功率'],
  ['remoteConnectionSuccessRate', '远程连接成功率'],
  ['remoteTaskSuccessRate', '远程任务成功率'],
  ['updateAdoption', '最新版本采用率'],
  ['updateReach', '更新触达率'],
  ['telemetryCoverage', '遥测覆盖率'],
];

function metricValue(key: keyof Analytics['metrics'], value: number | null): string {
  if (value === null) return '—';
  if (key === 'repeatTaskInstalls7d') return value.toLocaleString();
  if (key === 'firstSuccessfulTaskLatencySeconds') return `${value.toFixed(1)} 秒`;
  return pct(value);
}

function pct(value: number | null | undefined): string {
  if (value === null || value === undefined) return '—';
  return `${(value * 100).toFixed(1)}%`;
}

function fmtTime(ms: number | null | undefined): string {
  if (!ms) return '—';
  return new Date(ms).toLocaleString('zh-CN', { hour12: false });
}

function retentionCell(w: RetentionWindow): string {
  if (w.pending) return '观察中';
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
  useTheme();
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
        <Brand />
        <h1>登录工作台</h1>
        <p>DSH Go Mac · 仅限授权管理员</p>
        <label className="field">
          <span>管理员账号</span>
          <input
            value={username}
            onChange={(e) => setUsername(e.target.value)}
            autoComplete="username"
            autoFocus
            required
          />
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

  const request = useRef(0);
  const [active, setActive] = useState<string>('overview');
  const [view, setView] = useState<'analytics' | 'keys' | 'usage' | 'docs'>('analytics');
  useEffect(() => {
    if (!data) return;
    const track = () => {
      let id: string = 'overview';
      for (const [key] of SECTIONS)
        if ((document.getElementById(key)?.getBoundingClientRect().top ?? Infinity) <= 96) id = key;
      if (innerHeight + scrollY >= document.documentElement.scrollHeight - 3) id = 'ingestion';
      setActive(id);
    };
    track();
    window.addEventListener('scroll', track, { passive: true });
    return () => window.removeEventListener('scroll', track);
  }, [data]);
  useEffect(() => {
    const nav = document.querySelector('nav');
    const el = nav?.querySelector<HTMLElement>('[aria-current]');
    if (nav && el && nav.scrollWidth > nav.clientWidth)
      nav.scrollLeft = el.offsetLeft - nav.clientWidth / 2 + el.offsetWidth / 2;
  }, [active, data !== null]);
  const load = useCallback(async () => {
    const id = ++request.current;
    setLoading(true);
    try {
      const next = await fetchAnalytics(days);
      if (id !== request.current) return;
      setData(next);
      setError(null);
    } catch (err) {
      if (id !== request.current) return;
      if (err instanceof AuthError) {
        onSignedOut();
        return;
      }
      setError('加载失败：服务暂时不可用，稍后自动重试。');
    } finally {
      if (id === request.current) setLoading(false);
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

  const apiNav = (
    <div className="nav-group">
      <div className="nav-title">开放接口</div>
      <div className="nav api-nav" aria-label="API 管理">
        <button aria-current={view === 'keys' ? 'location' : undefined} onClick={() => setView('keys')}>
          <Icon name="keys" />
          API 密钥
        </button>
        <button aria-current={view === 'usage' ? 'location' : undefined} onClick={() => setView('usage')}>
          <Icon name="usage" />
          API 使用统计
        </button>
        <button aria-current={view === 'docs' ? 'location' : undefined} onClick={() => setView('docs')}>
          <Icon name="docs" />
          API 文档
        </button>
      </div>
    </div>
  );

  if (view !== 'analytics') {
    const title = view === 'keys' ? 'API 密钥' : view === 'usage' ? 'API 使用统计' : 'API 文档';
    return (
      <div className="layout">
        <aside className="sidebar">
          <Brand />
          {apiNav}
          <div className="sidebar-foot">
            <button className="btn ghost" aria-label="切换主题" onClick={toggleTheme}>
              <Icon name="theme" />
              <span>{theme === 'dark' ? '浅色模式' : '深色模式'}</span>
            </button>
            <button className="btn ghost" aria-label="退出登录" onClick={signOut}>
              <Icon name="exit" />
              <span>退出登录</span>
            </button>
          </div>
        </aside>
        <main className="main">
          <div className="topbar">
            <div>
              <div className="eyebrow">DSH GO MAC · INSIGHTS API</div>
              <h1>{title}</h1>
            </div>
            <div className="controls">
              <button className="btn" onClick={() => setView('analytics')}>
                返回概览
              </button>
            </div>
          </div>
          {view === 'keys' ? (
            <ApiKeys onSignedOut={onSignedOut} />
          ) : view === 'usage' ? (
            <ApiUsage onSignedOut={onSignedOut} />
          ) : (
            <ApiDocs />
          )}
        </main>
      </div>
    );
  }

  if (!data) {
    return (
      <div className="layout">
        <aside className="sidebar">
          <Brand />
          {apiNav}
          <div className="sidebar-foot">
            <button className="btn ghost" aria-label="切换主题" onClick={toggleTheme}>
              <Icon name="theme" />
              <span>{theme === 'dark' ? '浅色模式' : '深色模式'}</span>
            </button>
            <button className="btn ghost" aria-label="退出登录" onClick={signOut}>
              <Icon name="exit" />
              <span>退出登录</span>
            </button>
          </div>
        </aside>
        <main className="main">
          <div className="topbar">
            <h1>DSH Insights</h1>
            <button className="btn ghost" onClick={toggleTheme}>
              {theme === 'dark' ? '浅色' : '深色'}
            </button>
          </div>
          {error ? (
            <div className="banner">{error}</div>
          ) : (
            <p className="muted">{loading ? '加载中…' : '暂无数据'}</p>
          )}
        </main>
      </div>
    );
  }

  const {
    kpis,
    trends,
    versions,
    platforms,
    geo,
    models,
    features,
    activation,
    metrics,
    coverage,
    updateFunnel,
    retention,
    stability,
    ingestion,
  } = data;
  const labels = trends.map((t) => t.day);

  return (
    <div className="layout">
      <aside className="sidebar">
        <Brand />
        <nav className="nav" aria-label="分析目录">
          {SECTIONS.map(([id, label]) => (
            <a key={id} href={'#' + id} aria-current={active === id ? 'location' : undefined}>
              <Icon name={id} />
              {label}
            </a>
          ))}
        </nav>
        {apiNav}
        <div className="sidebar-foot">
          <button className="btn ghost" aria-label="切换主题" onClick={toggleTheme}>
            <Icon name="theme" />
            <span>{theme === 'dark' ? '浅色模式' : '深色模式'}</span>
          </button>
          <button className="btn ghost" aria-label="退出登录" onClick={signOut}>
            <Icon name="exit" />
            <span>退出登录</span>
          </button>
        </div>
      </aside>
      <main className="main">
        <div className="topbar" id="overview">
          <div>
            <div className="eyebrow">DSH GO MAC</div>
            <h1>产品概览</h1>
          </div>
          <div className="controls">
            <button className="btn refresh" aria-label="刷新" disabled={loading} onClick={() => void load()}>
              <Icon name="refresh" />
            </button>
            <Share key={data.rangeDays} data={data} disabled={data.rangeDays !== days} />
          </div>
        </div>
        <div className="meta">
          {data.asOfDay} UTC · 已授权安装 ·{' '}
          {new Date(data.generatedAt).toLocaleTimeString('zh-CN', { hour12: false })} {loading ? '刷新中' : '更新'}
        </div>
        {error && (
          <div className="banner">
            {error} 当前显示上次成功加载的数据。
            <button className="btn" onClick={() => setDays(data.rangeDays)}>
              恢复范围
            </button>
          </div>
        )}
        <div className="stats hero">
          <Stat label="日活跃 · DAU" value={kpis.dau} sub={'今日新增 ' + ingestion.installsToday + ' 台'} />
          <Stat label="周活跃 · WAU" value={kpis.wau} sub="近 7 日去重" />
          <Stat label="月活跃 · MAU" value={kpis.mau} sub={'累计授权 ' + kpis.installsTotal + ' 台'} />
          <Stat
            label="最新版本采用率"
            value={pct(kpis.latestVersionAdoption)}
            sub={
              kpis.latestVersion
                ? 'v' +
                  kpis.latestVersion +
                  (kpis.latestVersionIsPrerelease ? '（预发布）' : '') +
                  ' · ' +
                  kpis.latestVersionInstalls +
                  ' 台' +
                  (kpis.latestPrerelease && !kpis.latestVersionIsPrerelease ? ' · RC ' + kpis.latestPrerelease : '')
                : '暂无版本'
            }
          />
        </div>
        <section className="section">
          <div className="section-head">
            <h2>活跃安装</h2>
            <div className="segmented" role="group" aria-label="趋势范围">
              {RANGES.map((range) => (
                <button key={range} aria-pressed={range === days} onClick={() => setDays(range)}>
                  {range} 天
                </button>
              ))}
            </div>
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
            <span>
              <i style={{ background: 'var(--chart-a)' }} />
              DAU
            </span>
            <span>
              <i style={{ background: 'var(--chart-b)' }} />
              WAU
            </span>
            <span>
              <i style={{ background: 'var(--chart-c)' }} />
              MAU
            </span>
          </div>
        </section>

        <div className="digest">
          <Stat label="近 30 日新增" value={kpis.newInstalls30d} />
          <Stat label="近 30 日活跃" value={kpis.activeInstalls} />
          <Stat label="无异常退出占比" value={pct(kpis.crashFreeRate)} />
          <Stat label="最近接收" value={fmtTime(kpis.lastBatchAt)} />
        </div>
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
            <span>
              <i style={{ background: 'var(--chart-a)' }} />
              每日活跃安装（DAU）
            </span>
            <span>
              <i style={{ background: 'var(--chart-b)' }} />
              当日首次授权活跃安装
            </span>
          </div>
        </section>

        <section id="versions" className="section">
          <div className="section-head">
            <h2>版本分布</h2>
            <span className="sub">近 30 日每台安装最后上报的版本</span>
          </div>
          <div className="grid-2">
            <div>
              <div className="sub">客户端版本</div>
              <BarList
                items={versions.map((v) => ({
                  label: v.prerelease ? `${v.version} · RC` : v.version,
                  value: v.installs,
                  hint: pct(v.share) + (v.isLatest ? ' · 最新' : ''),
                  accent: v.isLatest,
                }))}
              />
            </div>
            <div>
              <div className="sub" style={{ marginBottom: 8 }}>
                macOS 大版本
              </div>
              <BarList
                items={platforms.macos.map((p) => ({
                  label: `macOS ${p.name}`,
                  value: p.installs,
                  hint: pct(p.share),
                }))}
              />
            </div>
            <div>
              <div className="sub" style={{ marginBottom: 8 }}>
                CPU 架构（进程，旧客户端口径）
              </div>
              <BarList
                items={platforms.arch.map((p) => ({ label: p.name, value: p.installs, hint: pct(p.share) }))}
              />
            </div>

            <div>
              <div className="sub" style={{ marginBottom: 8 }}>
                硬件架构（原生检测，历史未上报记 unknown）
              </div>
              <BarList
                items={(platforms.hardware_arch ?? []).map((p) => ({
                  label: p.name,
                  value: p.installs,
                  hint: pct(p.share),
                }))}
              />
            </div>
            <div>
              <div className="sub">原生检测 · 进程架构</div>
              <BarList
                items={(platforms.process_arch ?? []).map((p) => ({
                  label: p.name,
                  value: p.installs,
                  hint: pct(p.share),
                }))}
              />
            </div>
            <div>
              <div className="sub" style={{ marginBottom: 8 }}>
                运行环境
              </div>
              <BarList
                items={(platforms.runtime ?? []).map((p) => ({
                  label: p.name,
                  value: p.installs,
                  hint: pct(p.share),
                }))}
              />
            </div>
            <div>
              <div className="sub" style={{ marginBottom: 8 }}>
                转译状态
              </div>
              <BarList
                items={(platforms.translation ?? []).map((p) => ({
                  label: p.name,
                  value: p.installs,
                  hint: pct(p.share),
                }))}
              />
            </div>
          </div>
        </section>

        <div className="pair">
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
        </div>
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
                    <th>安装数</th>
                    <th>覆盖率</th>
                    <th>次数</th>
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
            <Stat
              label="发送后完成任务"
              value={pct(activation.firstTaskCompletionRate)}
              sub={
                activation.resultObservedInstalls
                  ? `完成 ${activation.firstTaskCompletedInstalls} / 发送 ${activation.firstSendInstalls} 台，其中 ${activation.resultObservedInstalls} 台有结果上报`
                  : '暂无对应任务结果，暂不计算'
              }
            />
            <Stat
              label="任务成功率"
              value={pct(activation.taskSuccessRate)}
              sub={`成功 ${activation.tasks.done} · 失败 ${activation.tasks.failed} · 取消 ${activation.tasks.cancelled}`}
            />
            <Stat
              label="首次发送后回访"
              value={pct(activation.revisitAfterFirstSendRate)}
              sub={`后续日期再次活跃 ${activation.revisitedInstalls} / ${activation.revisitEligibleInstalls} 台，排除今日首次发送`}
            />
            <Stat
              label="多日完成任务"
              value={activation.repeatTaskInstalls7d?.toLocaleString() ?? '—'}
              sub="近 7 个 UTC 日内，至少 2 天有成功任务的安装数"
            />
          </div>
          <p className="sub">
            仅统计已开启统计并成功上报的安装。旧版任务结果可能缺失。首次事件以统计窗口内可见记录为准，同日事件无法判断先后。
          </p>
          {activation.stages.length === 0 ? (
            <p className="empty">暂无激活数据</p>
          ) : (
            <div className="table-wrap">
              <table>
                <thead>
                  <tr>
                    <th>阶段</th>
                    <th>安装数</th>
                    <th>占比</th>
                    <th>次数</th>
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

        <section id="metrics" className="section">
          <div className="section-head">
            <h2>关键指标</h2>
            <span className="sub">每项附分子 / 分母 / 样本与充分性 · 样本不足或不可计算时显示 —</span>
          </div>
          <div className="table-wrap">
            <table>
              <thead>
                <tr>
                  <th>指标</th>
                  <th>数值</th>
                  <th>分子 / 分母</th>
                  <th>样本</th>
                  <th>状态</th>
                  <th>口径与限制</th>
                </tr>
              </thead>
              <tbody>
                {METRIC_ROWS.map(([key, label]) => {
                  const m = metrics[key];
                  return (
                    <tr key={key}>
                      <td>{label}</td>
                      <td>{metricValue(key, m.value)}</td>
                      <td>
                        {m.numerator === null || m.denominator === null
                          ? '—'
                          : `${m.numerator.toLocaleString()} / ${m.denominator.toLocaleString()}`}
                      </td>
                      <td>{m.sample.toLocaleString()}</td>
                      <td>{m.value === null ? '不可计算' : m.sufficient ? '样本充足' : '样本不足'}</td>
                      <td className="sub">{m.note}</td>
                    </tr>
                  );
                })}
              </tbody>
            </table>
          </div>
          <div className="section-head" style={{ marginTop: 20 }}>
            <h3 className="sub" style={{ margin: 0 }}>
              遥测覆盖率（按客户端版本）
            </h3>
            <span className="sub">
              活跃安装 {coverage.activeInstalls} · 有功能事件 {coverage.withFeatureEvent} · 有任务结果{' '}
              {coverage.withTaskOutcome} · 有引擎上报 {coverage.withEngineReport} · 有原生架构事实{' '}
              {coverage.withHardwareFacts}
            </span>
          </div>
          {coverage.byVersion.length === 0 ? (
            <p className="empty">暂无覆盖率数据</p>
          ) : (
            <div className="table-wrap">
              <table>
                <thead>
                  <tr>
                    <th>版本</th>
                    <th>活跃安装</th>
                    <th>有功能事件</th>
                    <th>有任务结果</th>
                    <th>有引擎上报</th>
                    <th>有原生架构事实</th>
                    <th>遥测覆盖率</th>
                  </tr>
                </thead>
                <tbody>
                  {coverage.byVersion.map((row) => (
                    <tr key={row.version}>
                      <td>{row.version}</td>
                      <td>{row.installs.toLocaleString()}</td>
                      <td>{row.withFeatureEvent.toLocaleString()}</td>
                      <td>{row.withTaskOutcome.toLocaleString()}</td>
                      <td>{row.withEngineReport.toLocaleString()}</td>
                      <td>{row.withHardwareFacts.toLocaleString()}</td>
                      <td>{pct(row.telemetryCoverage)}</td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          )}
          <p className="sub" style={{ marginTop: 10 }}>
            覆盖率为 0 表示该版本有活跃安装但未上报对应事件，不代表未使用；旧版客户端缺少的字段按未知处理，不推算为真实零值。
          </p>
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
            各阶段分别按安装实例去重，可能涉及不同实例。升级启动数包括手动更新后首次启动的上报。仅下载或打开 DMG
            不计入升级。
          </p>
        </section>

        <section id="retention" className="section">
          <div className="section-head">
            <h2>分组留存</h2>
            <span className="sub">按首次授权活跃日分组 · D1 / D7 / D30 精确日回访率</span>
          </div>
          <div className="digest retention">
            {retentionSummary(retention).map(({ key, eligible, retained, rate }) => (
              <Stat
                key={key}
                label={key.toUpperCase() + ' 留存'}
                value={pct(rate)}
                sub={eligible ? retained + ' / ' + eligible + ' 台' : '观察中'}
              />
            ))}
          </div>
          {retention.length === 0 ? (
            <p className="empty">暂无留存队列</p>
          ) : (
            <div className="table-wrap">
              <table>
                <thead>
                  <tr>
                    <th>队列首日</th>
                    <th>样本</th>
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
            留存按已结束观察期的样本加权。查看 D30 请切换至 90 天。按授权安装实例统计，同一个人可能有多个安装。
          </p>
        </section>

        <section id="stability" className="section">
          <div className="section-head">
            <h2>稳定性</h2>
            <span className="sub">标准化错误类别 · 诊断代码 · 异常退出标志 · 近 30 日</span>
          </div>
          <div className="grid-2">
            <div>
              <div className="sub" style={{ marginBottom: 8 }}>
                错误类别
              </div>
              <BarList
                items={stability.errorCategories.map((e) => ({
                  label: e.category,
                  value: e.uses,
                  hint: `影响 ${e.installs} 台（去重）`,
                }))}
                empty="暂无错误类别上报"
              />
              <p className="sub" style={{ marginTop: 8 }}>
                次数为节流后的上报计数，台数为去重后的受影响安装数；未知错误不等于崩溃。
              </p>
              <div className="sub" style={{ margin: '14px 0 8px' }}>
                诊断代码（固定枚举，不含错误文本）
              </div>
              <BarList
                items={(stability.diagnosticCodes ?? []).map((e) => ({
                  label: e.code,
                  value: e.uses,
                  hint: `影响 ${e.installs} 台（去重）`,
                }))}
                empty="暂无诊断代码上报（2.4.1-rc.3 起启用）"
              />
            </div>
            <div>
              <div className="sub" style={{ marginBottom: 8 }}>
                按版本 · 安装日稳定率
              </div>
              {stability.byVersion.length === 0 ? (
                <p className="empty">暂无会话数据</p>
              ) : (
                <div className="table-wrap">
                  <table>
                    <thead>
                      <tr>
                        <th>版本</th>
                        <th>安装日</th>
                        <th>异常日</th>
                        <th>稳定率</th>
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
              <p className="sub" style={{ marginTop: 8 }}>
                「异常日」是未经过正常退出流程的安装日：崩溃、强制退出、断电与未知原因都记在这里，无法区分时保留为未知，不等同于应用崩溃。系统注销 / 重启 / 关机单独记为 system_quit
                {stability.systemQuitInstalls ? `（近 30 日 ${stability.systemQuitInstalls} 台）` : ''}，不计入异常。
              </p>
            </div>
          </div>
        </section>

        <section id="ingestion" className="section">
          <div className="section-head">
            <h2>数据接收状态</h2>
            <span className="sub">柱状图为近 14 天批次数 · 不保留原始 IP 与访问日志</span>
          </div>
          <Sparkbars values={ingestion.series.map((d) => d.batches)} labels={ingestion.series.map((d) => d.day)} />
          <div className="stats" style={{ marginTop: 14, marginBottom: 0 }}>
            <Stat label="最近接收" value={fmtTime(ingestion.lastBatchAt)} />
            <Stat label="今日活跃安装" value={ingestion.activeToday} />
            <Stat label="今日新增授权安装" value={ingestion.installsToday} />
            <Stat
              label="近 14 天批次"
              value={ingestion.windowBatches ?? ingestion.series.reduce((sum, d) => sum + d.batches, 0)}
              sub={`近 14 天事件 ${(ingestion.windowEvents ?? ingestion.series.reduce((sum, d) => sum + d.events, 0)).toLocaleString()} · 拒绝 ${ingestion.windowRejected ?? ingestion.series.reduce((sum, d) => sum + d.rejected, 0)}`}
            />
            <Stat
              label="累计批次（全部时间）"
              value={ingestion.lifetimeBatches ?? ingestion.totalBatches}
              sub={`累计事件 ${(ingestion.lifetimeEvents ?? ingestion.totalEvents).toLocaleString()} · 拒绝 ${ingestion.lifetimeRejected ?? ingestion.rejectedBatches}`}
            />
          </div>
          <p className="sub" style={{ marginTop: 10 }}>
            窗口字段 window* 为近 {ingestion.windowDays ?? 14} 个 UTC 日合计，lifetime* 为全部时间累计；旧字段 total* / rejectedBatches 为累计值别名。
          </p>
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
