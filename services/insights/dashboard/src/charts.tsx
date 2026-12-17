import { useMemo } from 'react';

export interface LineSeries {
  label: string;
  color: string;
  values: number[];
}

export function LineChart({
  series,
  labels,
  height = 200,
}: {
  series: LineSeries[];
  labels: string[];
  height?: number;
}) {
  const width = 720;
  const padding = { top: 14, right: 14, bottom: 24, left: 40 };
  const innerW = width - padding.left - padding.right;
  const innerH = height - padding.top - padding.bottom;
  const max = useMemo(() => {
    const all = series.flatMap((s) => s.values);
    return Math.max(1, ...all);
  }, [series]);
  const count = Math.max(1, labels.length - 1);
  const x = (i: number) => padding.left + (i / count) * innerW;
  const y = (v: number) => padding.top + innerH - (v / max) * innerH;
  const ticks = [0, 0.25, 0.5, 0.75, 1].map((t) => Math.round(max * t));
  const labelStep = labels.length > 16 ? Math.ceil(labels.length / 8) : 1;

  return (
    <svg className="chart" viewBox={`0 0 ${width} ${height}`} role="img" aria-label="趋势图">
      {ticks.map((tick) => (
        <g key={tick}>
          <line x1={padding.left} x2={width - padding.right} y1={y(tick)} y2={y(tick)} className="grid" />
          <text x={padding.left - 8} y={y(tick) + 4} className="axis" textAnchor="end">
            {tick}
          </text>
        </g>
      ))}
      {labels.map((label, i) =>
        i % labelStep === 0 ? (
          <text key={label} x={x(i)} y={height - 6} className="axis" textAnchor="middle">
            {label.slice(5)}
          </text>
        ) : null,
      )}
      {series.map((s) => {
        if (s.values.length === 0) return null;
        const points = s.values.map((v, i) => `${x(i)},${y(v)}`).join(' ');
        return (
          <g key={s.label}>
            <polyline points={points} fill="none" stroke={s.color} strokeWidth={2} strokeLinejoin="round" strokeLinecap="round" />
            {s.values.map((v, i) => (
              <circle key={i} cx={x(i)} cy={y(v)} r={s.values.length > 40 ? 1.5 : 2.5} fill={s.color}>
                <title>{`${labels[i] ?? ''} · ${s.label}: ${v}`}</title>
              </circle>
            ))}
          </g>
        );
      })}
    </svg>
  );
}

export function BarList({
  items,
  empty = '暂无数据',
}: {
  items: { label: string; value: number; hint?: string; accent?: boolean }[];
  empty?: string;
}) {
  if (items.length === 0) return <p className="empty">{empty}</p>;
  const max = Math.max(1, ...items.map((item) => item.value));
  return (
    <ul className="bar-list">
      {items.map((item) => (
        <li key={item.label}>
          <div className="bar-head">
            <span className="bar-label">
              {item.label}
              {item.accent ? <span className="badge">最新</span> : null}
            </span>
            <span className="bar-value">
              {item.value.toLocaleString()}
              {item.hint ? <span className="hint"> · {item.hint}</span> : null}
            </span>
          </div>
          <div className="bar-track">
            <div className="bar-fill" style={{ width: `${Math.max(2, (item.value / max) * 100)}%` }} />
          </div>
        </li>
      ))}
    </ul>
  );
}

export function Sparkbars({ values, labels }: { values: number[]; labels?: string[] }) {
  if (values.length === 0) return <p className="empty">暂无数据</p>;
  const max = Math.max(1, ...values);
  return (
    <div className="sparkbars" role="img" aria-label="每日接收量">
      {values.map((value, i) => (
        <div key={i} className="spark-col" title={`${labels?.[i] ?? ''}: ${value}`}>
          <div className="spark-fill" style={{ height: `${Math.max(3, (value / max) * 100)}%` }} />
        </div>
      ))}
    </div>
  );
}

export function Stat({ label, value, sub }: { label: string; value: string | number; sub?: string }) {
  return (
    <div className="stat">
      <div className="stat-label">{label}</div>
      <div className="stat-value">{typeof value === 'number' ? value.toLocaleString() : value}</div>
      {sub ? <div className="stat-sub">{sub}</div> : null}
    </div>
  );
}
