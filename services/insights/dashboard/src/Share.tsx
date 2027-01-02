import { useEffect, useRef, useState } from 'react';
import type { Analytics } from './api';

const paths = {
  overview: 'M3 3h7v7H3z M14 3h7v7h-7z M3 14h7v7H3z M14 14h7v7h-7z',
  trends: 'M2 18l7-8 4 4 9-10 M16 4h6v6',
  versions: 'M12 2 2 7l10 5 10-5z M2 12l10 5 10-5 M2 17l10 5 10-5',
  geo: 'M2 12h20 M12 2a10 10 0 1 0 .01 0 M12 2q-8 10 0 20 8-10 0-20',
  models: 'M12 2 3 7v10l9 5 9-5V7z M3 7l9 5 9-5 M12 12v10',
  features: 'M4 20V9 M12 20V3 M20 20v-7',
  activation: 'M2 4h20l-8 10v6l-4 2v-8z',
  metrics: 'M4 19V5 M4 19h16 M8 15l3-5 3 3 4-7',
  updates: 'M12 3v13 M6 10l6 6 6-6 M3 16v5h18v-5',
  retention: 'M3 11a9 9 0 1 1 2 7 M3 5v6h6 M12 7v6l4 2',
  stability: 'M2 12h5l3-9 4 18 3-9h5',
  ingestion: 'M3 4h18v16H3z M3 13h5l2 3h4l2-3h5',
  refresh: 'M21 4v6h-6 M3 20v-6h6 M21 10a9 9 0 0 0-17-2 M3 14a9 9 0 0 0 17 2',
  copy: 'M9 9h12v13H9z M5 16H3V2h12v3',
  check: 'M3 12l6 6L21 5',
  theme: 'M12 2a10 10 0 1 0 .01 0 M12 2v20 M12 3a9 9 0 0 1 0 18Z',
  exit: 'M10 3H3v18h7 M8 12h14l-5-5 M22 12l-5 5',
  keys: 'M14 7a4 4 0 1 0-3.5 4L9 12.5H7v2H5v2H2v-3l6.5-6.5A4 4 0 0 1 14 7z M15.5 6.5h.01',
  usage: 'M4 20V4 M4 20h16 M8 16v-5 M12 16V7 M16 16v-8 M20 16v-3',
  docs: 'M6 2h9l5 5v15H6z M15 2v5h5 M9 12h8 M9 16h8',
  plus: 'M12 5v14 M5 12h14',
  eye: 'M2 12s4-7 10-7 10 7 10 7-4 7-10 7S2 12 2 12z M12 9a3 3 0 1 0 .01 0',
  eyeOff: 'M3 3l18 18 M10.6 6.2A9.6 9.6 0 0 1 12 6c6 0 10 6 10 6a17 17 0 0 1-3.2 3.8 M6.5 6.7A17 17 0 0 0 2 12s4 6 10 6c1.5 0 2.9-.4 4.1-1 M9.9 9.9a3 3 0 0 0 4.2 4.2',
  trash: 'M4 7h16 M9 7V4h6v3 M6 7l1 14h10l1-14 M10 11v6 M14 11v6',
  rotate: 'M21 4v6h-6 M3 20v-6h6 M20.5 10a8.5 8.5 0 0 0-15-3 M3.5 14a8.5 8.5 0 0 0 15 3',
};
export function Icon({ name }: { name: keyof typeof paths }) {
  return (
    <svg
      width="18"
      height="18"
      viewBox="0 0 24 24"
      fill="none"
      aria-hidden="true"
      stroke="currentColor"
      strokeWidth="1.7"
      strokeLinecap="round"
      strokeLinejoin="round"
    >
      <path d={paths[name]} />
    </svg>
  );
}

export function retentionSummary(rows: Analytics['retention']) {
  return (['d1', 'd7', 'd30'] as const).map((key) => {
    const valid = rows.map((row) => row[key]).filter((w) => !w.pending && w.retained !== null);
    const eligible = valid.reduce((v, w) => v + w.eligible, 0);
    const retained = valid.reduce((v, w) => v + (w.retained ?? 0), 0);
    return { key, eligible, retained, rate: eligible ? retained / eligible : null };
  });
}
export function snapshot(d: Analytics) {
  const {
    generatedAt,
    utcDay,
    asOfDay,
    rangeDays,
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
  } = d;
  const summary = {
    generatedAt,
    utcDay,
    asOfDay,
    rangeDays,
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
  };
  return [
    '# DSH Go Mac · Insights / 匿名汇总',
    '生成时间 ' +
      generatedAt +
      '，统计截至 ' +
      asOfDay +
      ' UTC。今天的数据尚未完整。统计单位为已授权的安装实例，不能推算总用户或下载量。',
    'trends 覆盖 ' +
      rangeDays +
      ' 天，DAU/WAU/MAU 按 1/7/30 个 UTC 日去重。分布、功能、激活、指标、覆盖率、稳定性近 30 天，更新漏斗近 90 天，接收序列近 14 天（ingestion.window* 为近 14 天窗口合计，lifetime* 为累计，total*/rejectedBatches 为累计旧别名）。时间戳 lastBatchAt 为 Unix 毫秒。',
    'share、rate、conversion、adoption 为小数。null 表示暂无可计算结果。留存按精确日，排除 pending 后用 retained 合计 / eligible 合计。首次任务完成率的分母为有任务结果上报的安装数，旧版未上报结果不计为失败；未知错误次数不等于崩溃数。版本稳定性按安装日。版本排序中 RC 低于正式版：存在正式版时 latestVersion 取最高正式版，RC 仅记入 prerelease / latestPrerelease。',
    'metrics 中每项含 value / numerator / denominator / sample / sufficient / note：sufficient=false 表示样本不足或该指标当前无法从已存数据计算（如 firstSuccessfulTaskLatencySeconds 无时间戳、remoteTaskSuccessRate 无失败事件），value=null 不等于 0。',
    'coverage 为遥测覆盖率：byVersion 按客户端版本列出活跃安装数、有功能事件、有任务结果、有引擎上报、有原生架构事实的安装数及覆盖率；0 表示该版本有活跃安装但未上报，不等于未使用。',
    '更新各阶段分别去重，升级包含手动更新。conversion 为 upgraded / detected，分母为零时忽略。模型及功能可重叠。arch 是旧进程口径，不能直接推断硬件。',
    '汇总数据（JSON，weightedRetention 按已结算样本加权）',
    JSON.stringify({ ...summary, weightedRetention: retentionSummary(retention) }),
  ].join('\n');
}

export function CopyButton({
  text,
  label,
  doneLabel = '已复制',
  title,
  disabled,
  className = 'btn',
}: {
  text: string;
  label: string;
  doneLabel?: string;
  title?: string;
  disabled?: boolean;
  className?: string;
}) {
  const [done, setDone] = useState(false);
  const [raw, setRaw] = useState('');
  const modal = useRef<HTMLDialogElement>(null);
  const area = useRef<HTMLTextAreaElement>(null);
  useEffect(() => {
    if (raw) {
      modal.current?.showModal();
      area.current?.select();
    }
  }, [raw]);
  useEffect(() => {
    if (done) {
      const timer = setTimeout(() => setDone(false), 2000);
      return () => clearTimeout(timer);
    }
  }, [done]);
  async function copy() {
    try {
      await navigator.clipboard.writeText(text);
      setDone(true);
    } catch {
      setRaw(text);
    }
  }
  return (
    <>
      <button className={className} onClick={copy} disabled={disabled || done} title={title} aria-live="polite">
        <Icon name={done ? 'check' : 'copy'} />
        {done ? doneLabel : label}
      </button>
      <dialog ref={modal} onClose={() => setRaw('')} aria-label="手动复制">
        <h2>手动复制</h2>
        <p>浏览器未允许自动复制。请全选下方文字并复制。</p>
        <textarea readOnly ref={area} value={raw} onFocus={(e) => e.target.select()} aria-label="待复制内容" />
        <button className="btn" onClick={() => area.current?.select()}>
          全选
        </button>
        <button className="btn primary" onClick={() => modal.current?.close()}>
          关闭
        </button>
      </dialog>
    </>
  );
}

export function Share({ data, disabled }: { data: Analytics; disabled: boolean }) {
  const [done, setDone] = useState(false);
  const [raw, setRaw] = useState('');
  const modal = useRef<HTMLDialogElement>(null);
  const area = useRef<HTMLTextAreaElement>(null);
  useEffect(() => {
    if (raw) {
      modal.current?.showModal();
      area.current?.select();
    }
  }, [raw]);
  useEffect(() => {
    if (done) {
      const timer = setTimeout(() => setDone(false), 2000);
      return () => clearTimeout(timer);
    }
  }, [done]);
  async function copy() {
    const payload = snapshot(data);
    try {
      await navigator.clipboard.writeText(payload);
      setDone(true);
    } catch {
      setRaw(payload);
    }
  }
  return (
    <>
      <button
        className="btn primary"
        onClick={copy}
        disabled={disabled || done}
        aria-live="polite"
        title="复制当前全部汇总和每日明细，仅写入剪贴板"
      >
        <Icon name={done ? 'check' : 'copy'} />
        {done ? '已复制全部' : 'Copy for AI'}
      </button>
      <dialog ref={modal} onClose={() => setRaw('')} aria-label="手动复制">
        <h2>手动复制汇总</h2>
        <p>浏览器未允许自动复制。请全选下方文字并复制。</p>
        <textarea readOnly ref={area} value={raw} onFocus={(e) => e.target.select()} aria-label="完整汇总" />
        <button className="btn" onClick={() => area.current?.select()}>
          全选
        </button>
        <button className="btn primary" onClick={() => modal.current?.close()}>
          关闭
        </button>
      </dialog>
    </>
  );
}
