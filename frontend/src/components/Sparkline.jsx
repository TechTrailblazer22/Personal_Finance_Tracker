import React from 'react';

export default function Sparkline({
  data = [],
  width = 90,
  height = 28,
  color = '#6366f1',
  strokeWidth = 2,
  id = 'sparkline'
}) {
  if (!data || data.length < 2) {
    // If fewer than 2 points, render a gentle static placeholder wave
    data = [10, 15, 12, 18, 16, 22, 20];
  }

  const values = data.map(d => (typeof d === 'number' ? d : Number(d.val || d.amount || 0)));
  const min = Math.min(...values);
  const max = Math.max(...values);
  const range = max === min ? 1 : max - min;

  const padding = 3;
  const drawWidth = width - padding * 2;
  const drawHeight = height - padding * 2;

  const points = values.map((val, idx) => {
    const x = padding + (idx / (values.length - 1)) * drawWidth;
    const y = height - padding - ((val - min) / range) * drawHeight;
    return { x, y };
  });

  const polylinePoints = points.map(p => `${p.x.toFixed(1)},${p.y.toFixed(1)}`).join(' ');
  const lastPoint = points[points.length - 1];

  const gradientId = `spark-grad-${id}-${Math.random().toString(36).substr(2, 6)}`;

  // Area path closing down to bottom
  const areaPoints = `${points[0].x},${height} ${polylinePoints} ${lastPoint.x},${height}`;

  return (
    <div style={{ display: 'inline-flex', alignItems: 'center' }}>
      <svg width={width} height={height} style={{ overflow: 'visible' }}>
        <defs>
          <linearGradient id={gradientId} x1="0" y1="0" x2="0" y2="1">
            <stop offset="0%" stopColor={color} stopOpacity="0.35" />
            <stop offset="100%" stopColor={color} stopOpacity="0.0" />
          </linearGradient>
        </defs>

        {/* Shaded Area */}
        <polygon points={areaPoints} fill={`url(#${gradientId})`} />

        {/* Trend Polyline */}
        <polyline
          fill="none"
          stroke={color}
          strokeWidth={strokeWidth}
          strokeLinecap="round"
          strokeLinejoin="round"
          points={polylinePoints}
        />

        {/* Pulsing End Dot */}
        <circle cx={lastPoint.x} cy={lastPoint.y} r="3" fill={color} />
        <circle
          cx={lastPoint.x}
          cy={lastPoint.y}
          r="5"
          fill={color}
          opacity="0.3"
          className="sparkline-dot-pulse"
        />
      </svg>
    </div>
  );
}
