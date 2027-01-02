import { useCallback, useEffect, useRef, useState } from 'react';
import {
  AuthError,
  apiKeyAction,
  createApiKey,
  deleteApiKey,
  fetchApiKeys,
  updateApiKey,
  type ApiKey,
  type ApiKeysPayload,
  type ApiScope,
} from './api';
import { EXPIRY_PRESETS, SCOPE_LABELS, STATUS_LABELS, TEMPLATE_LABELS } from './apiMeta';
import { CopyButton, Icon } from './Share';

function fmt(iso: string | null): string {
  if (!iso) return '—';
  return new Date(iso).toLocaleString('zh-CN', { hour12: false });
}

function fmtMs(ms: number | null): string {
  if (!ms) return '—';
  return new Date(ms).toLocaleString('zh-CN', { hour12: false });
}

function OneTimeSecret({
  secret,
  title,
  notice,
  onClose,
}: {
  secret: string;
  title: string;
  notice: string;
  onClose: () => void;
}) {
  const [visible, setVisible] = useState(true);
  const modal = useRef<HTMLDialogElement>(null);
  useEffect(() => {
    modal.current?.showModal();
  }, []);
  const masked = `${secret.slice(0, 22)}…${secret.slice(-4)}`;
  return (
    <dialog
      ref={modal}
      className="dialog-wide"
      aria-label={title}
      onCancel={(e) => {
        e.preventDefault();
        onClose();
      }}
      onClose={onClose}
    >
      <h2>{title}</h2>
      <p className="banner warn">
        完整密钥只显示这一次。请立即保存；关闭后无法再次查看，服务器仅保存摘要，丢失只能轮换或重新创建。
      </p>
      <div className="key-reveal">
        <code aria-label="完整 API 密钥">{visible ? secret : masked}</code>
        <button className="btn" onClick={() => setVisible((v) => !v)} aria-label={visible ? '隐藏密钥' : '显示密钥'}>
          <Icon name={visible ? 'eyeOff' : 'eye'} />
          {visible ? '隐藏' : '显示'}
        </button>
        <CopyButton text={secret} label="复制密钥" doneLabel="已复制密钥" className="btn primary" title="仅复制到剪贴板，不写入浏览器存储" />
      </div>
      <p className="sub">{notice}</p>
      <p className="sub">密钥不会写入 LocalStorage / SessionStorage / URL 或日志；本页面关闭后即从内存清除。</p>
      <button className="btn primary" onClick={() => modal.current?.close()}>
        我已保存，关闭
      </button>
    </dialog>
  );
}

function EditDialog({
  initial,
  scopes,
  maxRate,
  onSave,
  onClose,
}: {
  initial: ApiKey;
  scopes: ApiScope[];
  maxRate: number;
  onSave: (patch: Record<string, unknown>) => Promise<void>;
  onClose: () => void;
}) {
  const modal = useRef<HTMLDialogElement>(null);
  const [name, setName] = useState(initial.name);
  const [description, setDescription] = useState(initial.description);
  const [selected, setSelected] = useState<ApiScope[]>(initial.scopes);
  const [rateLimit, setRateLimit] = useState(initial.rateLimit);
  const [error, setError] = useState<string | null>(null);
  const [busy, setBusy] = useState(false);
  useEffect(() => {
    modal.current?.showModal();
  }, []);
  const toggle = (scope: ApiScope) =>
    setSelected((current) => (current.includes(scope) ? current.filter((s) => s !== scope) : [...current, scope]));
  async function save() {
    setBusy(true);
    setError(null);
    try {
      await onSave({ name: name.trim(), description, scopes: selected, rateLimit: Number(rateLimit) });
      modal.current?.close();
    } catch (err) {
      setError(err instanceof Error ? err.message : '保存失败');
    } finally {
      setBusy(false);
    }
  }
  return (
    <dialog
      ref={modal}
      className="dialog-wide"
      aria-label="编辑 API 密钥"
      onCancel={(e) => {
        e.preventDefault();
        onClose();
      }}
      onClose={onClose}
    >
      <h2>编辑 API 密钥</h2>
      <p className="sub">脱敏标识 {initial.masked} · 修改权限立即生效。</p>
      <label className="field">
        <span>密钥名称</span>
        <input value={name} onChange={(e) => setName(e.target.value)} maxLength={80} />
      </label>
      <label className="field">
        <span>用途说明（可选）</span>
        <input value={description} onChange={(e) => setDescription(e.target.value)} maxLength={500} />
      </label>
      <label className="field">
        <span>请求频率限制（次/分钟，1–{maxRate}）</span>
        <input type="number" min={1} max={maxRate} value={rateLimit} onChange={(e) => setRateLimit(Number(e.target.value))} />
      </label>
      <div className="sub" style={{ marginBottom: 6 }}>
        权限范围（至少选择一项）
      </div>
      <div className="scope-grid">
        {scopes.map((scope) => (
          <label key={scope} className="scope-item">
            <input type="checkbox" checked={selected.includes(scope)} onChange={() => toggle(scope)} />
            <span>
              <code>{scope}</code>
              <small>{SCOPE_LABELS[scope]}</small>
            </span>
          </label>
        ))}
      </div>
      {error ? <div className="error">{error}</div> : null}
      <div className="row-actions">
        <button className="btn" onClick={() => modal.current?.close()}>
          取消
        </button>
        <button className="btn primary" disabled={busy || selected.length === 0} onClick={() => void save()}>
          {busy ? '保存中…' : '保存修改'}
        </button>
      </div>
    </dialog>
  );
}

export default function ApiKeys({ onSignedOut }: { onSignedOut: () => void }) {
  const [payload, setPayload] = useState<ApiKeysPayload | null>(null);
  const [error, setError] = useState<string | null>(null);
  const [notice, setNotice] = useState<string | null>(null);
  const [busy, setBusy] = useState(false);

  // Create form state.
  const [name, setName] = useState('');
  const [description, setDescription] = useState('');
  const [template, setTemplate] = useState('ai-agent');
  const [scopes, setScopes] = useState<ApiScope[]>([]);
  const [expiry, setExpiry] = useState('90');
  const [customExpiry, setCustomExpiry] = useState('');
  const [rateLimit, setRateLimit] = useState(30);
  const [formError, setFormError] = useState<string | null>(null);

  const [reveal, setReveal] = useState<{ secret: string; title: string; notice: string } | null>(null);
  const [editing, setEditing] = useState<ApiKey | null>(null);

  const load = useCallback(async () => {
    try {
      const next = await fetchApiKeys();
      setPayload(next);
      setScopes((current) => (current.length ? current : next.templates['ai-agent'] ?? next.scopes));
      setRateLimit((current) => (current ? current : next.defaults.rateLimit));
      setError(null);
    } catch (err) {
      if (err instanceof AuthError) onSignedOut();
      else setError('加载 API 密钥失败，请稍后重试。');
    }
  }, [onSignedOut]);

  useEffect(() => {
    void load();
  }, [load]);

  if (!payload) {
    return (
      <div>
        {error ? <div className="banner">{error}</div> : <p className="muted">加载中…</p>}
      </div>
    );
  }

  const { defaults, templates } = payload;

  function pickTemplate(value: string) {
    setTemplate(value);
    if (value !== 'custom') setScopes(templates[value] ?? []);
  }

  function toggleScope(scope: ApiScope) {
    setTemplate('custom');
    setScopes((current) => (current.includes(scope) ? current.filter((s) => s !== scope) : [...current, scope]));
  }

  async function submitCreate(event: React.FormEvent) {
    event.preventDefault();
    if (busy) return;
    setFormError(null);
    if (!name.trim()) return setFormError('请填写密钥名称');
    if (scopes.length === 0) return setFormError('请至少选择一项权限');
    let expiresAt: string | undefined;
    if (expiry === 'custom') {
      if (!customExpiry) return setFormError('请选择自定义到期时间');
      const when = new Date(customExpiry);
      if (!(when.getTime() > Date.now() + 60_000)) return setFormError('到期时间必须晚于当前时间');
      expiresAt = when.toISOString();
    }
    setBusy(true);
    try {
      const result = await createApiKey({
        name: name.trim(),
        description,
        scopes,
        rateLimit: Number(rateLimit),
        ...(expiresAt ? { expiresAt } : { ttlDays: Number(expiry) }),
      });
      if (result.secret) setReveal({ secret: result.secret, title: 'API 密钥已创建', notice: result.notice ?? '' });
      setName('');
      setDescription('');
      setNotice('密钥已创建，请保存弹窗中显示的唯一一次完整密钥。');
      await load();
    } catch (err) {
      if (err instanceof AuthError) onSignedOut();
      else setFormError(err instanceof Error ? err.message : '创建失败');
    } finally {
      setBusy(false);
    }
  }

  async function runAction(key: ApiKey, action: 'disable' | 'enable' | 'revoke' | 'rotate') {
    if (action === 'revoke' && !window.confirm(`确定撤销「${key.name}」？撤销后立即失效且不可恢复。`)) return;
    if (action === 'rotate' && !window.confirm(`确定轮换「${key.name}」的密钥？旧密钥会立即失效。`)) return;
    setNotice(null);
    try {
      const result = await apiKeyAction(key.id, action);
      if (result.secret) setReveal({ secret: result.secret, title: '密钥已轮换', notice: result.notice ?? '' });
      setNotice(
        action === 'disable'
          ? '已停用，密钥立即失效。'
          : action === 'enable'
            ? '已重新启用。'
            : action === 'revoke'
              ? '已撤销，密钥立即失效。'
              : null,
      );
      await load();
    } catch (err) {
      if (err instanceof AuthError) onSignedOut();
      else setError(err instanceof Error ? err.message : '操作失败');
    }
  }

  async function removeKey(key: ApiKey) {
    if (!window.confirm(`确定删除已撤销的密钥「${key.name}」？`)) return;
    try {
      await deleteApiKey(key.id);
      setNotice('已删除已撤销的密钥。');
      await load();
    } catch (err) {
      if (err instanceof AuthError) onSignedOut();
      else setError(err instanceof Error ? err.message : '删除失败');
    }
  }

  return (
    <div>
      {notice ? <div className="banner ok">{notice}</div> : null}
      {error ? <div className="banner">{error}</div> : null}

      <section className="section">
        <div className="section-head">
          <h2>创建 API 密钥</h2>
          <span className="sub">只读统计接口 · 仅管理员可见 · 完整密钥只显示一次</span>
        </div>
        <form className="panel" onSubmit={submitCreate}>
          <div className="form-grid">
            <label className="field">
              <span>密钥名称</span>
              <input value={name} onChange={(e) => setName(e.target.value)} placeholder="例如：Claude 周报" maxLength={80} required />
            </label>
            <label className="field">
              <span>用途说明（可选）</span>
              <input value={description} onChange={(e) => setDescription(e.target.value)} placeholder="谁在使用、用于什么" maxLength={500} />
            </label>
            <label className="field">
              <span>快捷模板</span>
              <select value={template} onChange={(e) => pickTemplate(e.target.value)}>
                {Object.entries(TEMPLATE_LABELS).map(([value, label]) => (
                  <option key={value} value={value}>
                    {label}
                  </option>
                ))}
              </select>
            </label>
            <label className="field">
              <span>有效期</span>
              <select value={expiry} onChange={(e) => setExpiry(e.target.value)}>
                {EXPIRY_PRESETS.map((preset) => (
                  <option key={preset.value} value={preset.value}>
                    {preset.label}
                  </option>
                ))}
              </select>
            </label>
            {expiry === 'custom' ? (
              <label className="field">
                <span>自定义到期时间（本地时间）</span>
                <input type="datetime-local" value={customExpiry} onChange={(e) => setCustomExpiry(e.target.value)} required />
              </label>
            ) : null}
            <label className="field">
              <span>请求频率限制（次/分钟，1–{defaults.maxRateLimit}）</span>
              <input
                type="number"
                min={1}
                max={defaults.maxRateLimit}
                value={rateLimit}
                onChange={(e) => setRateLimit(Number(e.target.value))}
                required
              />
            </label>
          </div>
          <div className="sub" style={{ margin: '12px 0 6px' }}>
            权限范围（{scopes.length}/{payload.scopes.length}）
          </div>
          <div className="scope-grid">
            {payload.scopes.map((scope) => (
              <label key={scope} className="scope-item">
                <input type="checkbox" checked={scopes.includes(scope)} onChange={() => toggleScope(scope)} />
                <span>
                  <code>{scope}</code>
                  <small>{SCOPE_LABELS[scope]}</small>
                </span>
              </label>
            ))}
          </div>
          {formError ? <div className="error">{formError}</div> : null}
          <div className="row-actions">
            <button className="btn primary" type="submit" disabled={busy}>
              <Icon name="plus" />
              {busy ? '创建中…' : '创建密钥'}
            </button>
          </div>
        </form>
      </section>

      <section className="section">
        <div className="section-head">
          <h2>已创建的密钥</h2>
          <span className="sub">共 {payload.keys.length} 个 · 撤销立即生效 · 数据库不保存明文密钥</span>
        </div>
        {payload.keys.length === 0 ? (
          <p className="empty">尚未创建 API 密钥</p>
        ) : (
          <div className="table-wrap">
            <table>
              <thead>
                <tr>
                  <th>名称</th>
                  <th>脱敏密钥</th>
                  <th>状态</th>
                  <th>权限</th>
                  <th>创建时间</th>
                  <th>到期时间</th>
                  <th>最近调用</th>
                  <th>调用次数</th>
                  <th>操作</th>
                </tr>
              </thead>
              <tbody>
                {payload.keys.map((key) => (
                  <tr key={key.id}>
                    <td>
                      <div>{key.name}</div>
                      {key.description ? <div className="sub">{key.description}</div> : null}
                    </td>
                    <td>
                      <code>{key.masked}</code>
                    </td>
                    <td>
                      <span className={`badge ${key.status}`}>{STATUS_LABELS[key.status] ?? key.status}</span>
                    </td>
                    <td className="sub">
                      {key.scopes.length === payload.scopes.length ? `全部 ${key.scopes.length} 项` : key.scopes.join(', ')}
                    </td>
                    <td>{fmt(key.createdAt)}</td>
                    <td>{fmt(key.expiresAt)}</td>
                    <td>{fmt(key.lastUsedAt)}</td>
                    <td>{key.requestCount.toLocaleString()}</td>
                    <td>
                      <div className="row-actions">
                        {key.status !== 'revoked' ? (
                          <>
                            <button className="btn small" onClick={() => setEditing(key)}>
                              编辑
                            </button>
                            {key.status === 'disabled' ? (
                              <button className="btn small" onClick={() => void runAction(key, 'enable')}>
                                启用
                              </button>
                            ) : (
                              <button className="btn small" onClick={() => void runAction(key, 'disable')}>
                                停用
                              </button>
                            )}
                            <button className="btn small" onClick={() => void runAction(key, 'rotate')}>
                              轮换
                            </button>
                            <button className="btn small danger" onClick={() => void runAction(key, 'revoke')}>
                              撤销
                            </button>
                          </>
                        ) : (
                          <button className="btn small danger" onClick={() => void removeKey(key)}>
                            <Icon name="trash" />
                            删除
                          </button>
                        )}
                      </div>
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        )}
        <p className="sub" style={{ marginTop: 10 }}>
          密钥格式 <code>dshi_live_&lt;public_id&gt;_&lt;secret&gt;</code>，secret 含 256 bit 随机熵。服务端仅保存 public id、secret 摘要、脱敏前后缀、名称、说明、权限、时间戳与限流配置。API 密钥只能访问只读 <code>/api/v1/*</code>，不能登录管理后台。
        </p>
      </section>

      {reveal ? (
        <OneTimeSecret
          secret={reveal.secret}
          title={reveal.title}
          notice={reveal.notice}
          onClose={() => setReveal(null)}
        />
      ) : null}
      {editing ? (
        <EditDialog
          initial={editing}
          scopes={payload.scopes}
          maxRate={defaults.maxRateLimit}
          onSave={async (patch) => {
            await updateApiKey(editing.id, patch);
            setNotice('已保存修改。');
            await load();
          }}
          onClose={() => setEditing(null)}
        />
      ) : null}
    </div>
  );
}
