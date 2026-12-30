import { useEffect, useRef, useState, useId } from 'react';
export interface LineSeries {
  label: string;
  color: string;
  values: number[];
}

export function LineChart({
  series,
  labels,
  height = 252,
}: {
  series: LineSeries[];
  labels: string[];
  height?: number;
}) {
  const box = useRef<HTMLDivElement>(null);
  const uid = useId();
  const [width, resize] = useState(720);
  const [point, select] = useState<number | null>(null);
  useEffect(() => {
    const observer = new ResizeObserver(([item]) => {
      if (item) resize(Math.max(180, item.contentRect.width));
    });
    observer.observe(box.current!);
    return () => observer.disconnect();
  }, []);
  const count = labels.length - 1;
  const top = 16,
    bottom = height - 30;
  const step = Math.max(1, Math.ceil(Math.max(...series.flatMap((s) => s.values), 0) / 4));
  const x = (i: number) => 30 + (i * (width - 51)) / Math.max(1, count);
  const y = (v: number) => bottom - (v / (4 * step)) * (bottom - top);
  const ticks = Math.min(count, Math.max(1, Math.floor((width - 51) / 74)));
  const i = point === null ? null : Math.min(point, count);
  return (
    <div className="plot" ref={box}>
      {count < 0 ? (
        <p className="empty">暂无趋势数据</p>
      ) : (
        <>
          <svg
            width="100%"
            height={height}
            viewBox={`0 0 ${width} ${height}`}
            role="slider"
            tabIndex={0}
            aria-label="逐日趋势，左右键查看"
            aria-valuemin={0}
            aria-valuemax={count}
            aria-valuenow={i ?? count}
            aria-valuetext={
              labels[i ?? count] + ' ' + series.map((s) => s.label + ' ' + s.values[i ?? count]).join(' ')
            }
            onKeyDown={(e) => {
              if (['ArrowLeft', 'ArrowRight'].includes(e.key)) {
                e.preventDefault();
                select(Math.min(count, Math.max(0, (i ?? count) + (e.key === 'ArrowLeft' ? -1 : 1))));
              }
              if (e.key === 'Escape') select(null);
            }}
            onBlur={() => select(null)}
            onPointerLeave={(e) => {
              if (e.pointerType === 'mouse') select(null);
            }}
            onPointerMove={(e) =>
              select(
                Math.max(
                  0,
                  Math.min(
                    count,
                    Math.round(
                      ((e.clientX - e.currentTarget.getBoundingClientRect().left - 30) * count) / (width - 51),
                    ),
                  ),
                ),
              )
            }
            onClick={(e) =>
              select(
                Math.max(
                  0,
                  Math.min(
                    count,
                    Math.round(
                      ((e.clientX - e.currentTarget.getBoundingClientRect().left - 30) * count) / (width - 51),
                    ),
                  ),
                ),
              )
            }
          >
            <defs>
              <linearGradient id={uid} x1="0" x2="0" y1="0" y2="1">
                <stop stopColor={series[0]?.color} stopOpacity=".16" />
                <stop offset="100%" stopColor={series[0]?.color} stopOpacity="0" />
              </linearGradient>
            </defs>
            {[0, 1, 2, 3, 4].map((j) => (
              <g key={j}>
                <line
                  x1="30"
                  x2={width - 21}
                  y1={y(j * step)}
                  y2={y(j * step)}
                  stroke="var(--line)"
                  strokeDasharray="3 4"
                />
                <text x="21" y={y(j * step) + 4} textAnchor="end">
                  {j * step}
                </text>
              </g>
            ))}
            {Array.from({ length: ticks + 1 }, (_, j) => Math.round((j * count) / (ticks || 1))).map((j) => (
              <text key={j} x={x(j)} y={height - 4} textAnchor="middle">
                {labels[j]?.slice(5)}
              </text>
            ))}
            {series.map((s, j) => {
              const points = s.values.map((v, k) => x(k) + ',' + y(v)).join(' ');
              return (
                <g key={s.label}>
                  {!j && (
                    <polygon
                      points={`${x(0)},${bottom} ${points} ${x(count)},${bottom}`}
                      fill={'url(#' + uid + ')'}
                    />
                  )}
                  <polyline
                    points={points}
                    stroke={s.color}
                    fill="none"
                    strokeWidth={2.4}
                    strokeLinejoin="round"
                    strokeLinecap="round"
                  />
                  <circle
                    cx={x(i ?? count)}
                    cy={y(s.values[i ?? count] ?? 0)}
                    r="4.5"
                    fill={s.color}
                    stroke="var(--card)"
                    strokeWidth="2"
                  />
                </g>
              );
            })}
            {i !== null && (
              <line x1={x(i)} x2={x(i)} y1={top} y2={bottom} stroke="var(--muted)" strokeDasharray="3 4" />
            )}
          </svg>
          {i !== null && (
            <div
              className="tip"
              style={{ left: Math.max(0, Math.min(width - 158, x(i) + (x(i) > width / 2 ? -166 : 12))) }}
            >
              {labels[i]}
              {series.map((s) => (
                <div key={s.label}>
                  {s.label}
                  <b>{s.values[i]}</b>
                </div>
              ))}
            </div>
          )}
        </>
      )}
    </div>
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
            <div
              className="bar-fill"
              style={{
                width: `${item.hint?.endsWith('%') ? Number.parseFloat(item.hint) : (item.value / max) * 100}%`,
              }}
            />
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
          <div className="spark-fill" style={{ height: `${(value / max) * 100}%` }} />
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
