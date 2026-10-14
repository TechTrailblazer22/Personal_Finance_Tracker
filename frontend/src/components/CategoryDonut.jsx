import React, { useState } from 'react';

const PALETTE = [
  '#6366f1', // Indigo
  '#38bdf8', // Cyan
  '#10b981', // Emerald
  '#f59e0b', // Amber
  '#f43f5e', // Rose
  '#8b5cf6', // Violet
  '#ec4899', // Pink
  '#14b8a6', // Teal
  '#eab308', // Yellow
  '#64748b', // Slate
];

export default function CategoryDonut({ data = [] }) {
  const [hoveredIdx, setHoveredIdx] = useState(null);

  if (!data || data.length === 0) {
    return (
      <div style={{ padding: '36px 0', textAlign: 'center', color: '#64748b' }}>
        No category spend data available.
      </div>
    );
  }

  const total = data.reduce((sum, item) => sum + item.amount, 0);
  if (total === 0) {
    return (
      <div style={{ padding: '36px 0', textAlign: 'center', color: '#64748b' }}>
        No expense transactions recorded.
      </div>
    );
  }

  // Calculate SVG donut segments
  const size = 200;
  const strokeWidth = 26;
  const radius = (size - strokeWidth) / 2;
  const center = size / 2;
  const circumference = 2 * Math.PI * radius;

  let cumulativeOffset = 0;
  const segments = data.map((item, idx) => {
    const ratio = item.amount / total;
    const strokeDasharray = `${ratio * circumference} ${circumference}`;
    const strokeDashoffset = -cumulativeOffset;
    cumulativeOffset += ratio * circumference;
    const color = PALETTE[idx % PALETTE.length];

    return {
      ...item,
      color,
      strokeDasharray,
      strokeDashoffset,
    };
  });

  const activeItem = hoveredIdx !== null ? data[hoveredIdx] : null;

  return (
    <div style={{ display: 'flex', alignItems: 'center', gap: '28px', flexWrap: 'wrap' }}>
      {/* SVG Donut */}
      <div style={{ position: 'relative', width: size, height: size, flexShrink: 0 }}>
        <svg width={size} height={size} viewBox={`0 0 ${size} ${size}`}>
          {/* Base track */}
          <circle
            cx={center}
            cy={center}
            r={radius}
            fill="transparent"
            stroke="rgba(255, 255, 255, 0.05)"
            strokeWidth={strokeWidth}
          />
          {segments.map((seg, idx) => {
            const isHovered = hoveredIdx === idx;
            return (
              <circle
                key={seg.category}
                cx={center}
                cy={center}
                r={radius}
                fill="transparent"
                stroke={seg.color}
                strokeWidth={isHovered ? strokeWidth + 4 : strokeWidth}
                strokeDasharray={seg.strokeDasharray}
                strokeDashoffset={seg.strokeDashoffset}
                strokeLinecap="round"
                transform={`rotate(-90 ${center} ${center})`}
                style={{
                  cursor: 'pointer',
                  transition: 'stroke-width 0.2s, opacity 0.2s',
                  opacity: hoveredIdx === null || isHovered ? 1 : 0.45,
                }}
                onMouseEnter={() => setHoveredIdx(idx)}
                onMouseLeave={() => setHoveredIdx(null)}
              />
            );
          })}
        </svg>

        {/* Center Text */}
        <div
          style={{
            position: 'absolute',
            top: 0,
            left: 0,
            right: 0,
            bottom: 0,
            display: 'flex',
            flexDirection: 'column',
            alignItems: 'center',
            justifyContent: 'center',
            pointerEvents: 'none',
          }}
        >
          <span style={{ fontSize: '0.7rem', color: '#94a3b8', textTransform: 'uppercase', fontWeight: 600 }}>
            {activeItem ? activeItem.category : 'Total Spend'}
          </span>
          <span style={{ fontSize: '1.25rem', fontWeight: 800, color: '#fff' }}>
            ₹{activeItem ? activeItem.amount.toLocaleString('en-IN') : total.toLocaleString('en-IN')}
          </span>
          <span style={{ fontSize: '0.72rem', color: activeItem ? PALETTE[hoveredIdx % PALETTE.length] : '#34d399', fontWeight: 700 }}>
            {activeItem ? `${activeItem.percentage}%` : '100%'}
          </span>
        </div>
      </div>

      {/* Legend */}
      <div style={{ flex: 1, minWidth: '180px', display: 'flex', flexDirection: 'column', gap: '8px' }}>
        {data.slice(0, 6).map((item, idx) => {
          const color = PALETTE[idx % PALETTE.length];
          const isHovered = hoveredIdx === idx;
          return (
            <div
              key={item.category}
              style={{
                display: 'flex',
                alignItems: 'center',
                justifyContent: 'space-between',
                padding: '6px 10px',
                borderRadius: '8px',
                background: isHovered ? 'rgba(255,255,255,0.06)' : 'transparent',
                cursor: 'pointer',
                transition: 'background 0.15s',
              }}
              onMouseEnter={() => setHoveredIdx(idx)}
              onMouseLeave={() => setHoveredIdx(null)}
            >
              <div style={{ display: 'flex', alignItems: 'center', gap: '8px' }}>
                <span style={{ width: '10px', height: '10px', borderRadius: '3px', background: color }}></span>
                <span style={{ fontSize: '0.82rem', color: '#cbd5e1', fontWeight: 500 }}>{item.category}</span>
              </div>
              <div style={{ textAlign: 'right' }}>
                <span style={{ fontSize: '0.82rem', fontWeight: 700, color: '#fff' }}>
                  ₹{item.amount.toLocaleString('en-IN')}
                </span>
                <span style={{ fontSize: '0.72rem', color: '#94a3b8', marginLeft: '6px' }}>
                  ({item.percentage}%)
                </span>
              </div>
            </div>
          );
        })}
      </div>
    </div>
  );
}
