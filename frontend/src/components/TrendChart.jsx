import React, { useState } from 'react';

export default function TrendChart({ data = [], height = 180 }) {
  const [hoveredIdx, setHoveredIdx] = useState(null);

  if (!data || data.length === 0) {
    return (
      <div style={{ height, display: 'flex', alignItems: 'center', justifyContent: 'center', color: '#64748b' }}>
        No trend history available.
      </div>
    );
  }

  // Find max value for scaling
  const maxVal = Math.max(...data.map(d => Math.max(d.spend || 0, d.income || 0, 100)), 500);

  return (
    <div style={{ width: '100%' }}>
      {/* Chart SVG */}
      <div style={{ height, display: 'flex', alignItems: 'flex-end', gap: '16px', padding: '12px 8px 24px 8px', borderBottom: '1px solid rgba(255,255,255,0.08)', position: 'relative' }}>
        {data.map((item, idx) => {
          const spendH = Math.max(8, (item.spend / maxVal) * (height - 40));
          const incomeH = item.income ? Math.max(8, (item.income / maxVal) * (height - 40)) : 0;
          const isHovered = hoveredIdx === idx;

          return (
            <div
              key={item.month_key || idx}
              style={{
                flex: 1,
                display: 'flex',
                flexDirection: 'column',
                alignItems: 'center',
                height: '100%',
                justifyContent: 'flex-end',
                cursor: 'pointer',
                position: 'relative',
              }}
              onMouseEnter={() => setHoveredIdx(idx)}
              onMouseLeave={() => setHoveredIdx(null)}
            >
              {/* Tooltip on hover */}
              {isHovered && (
                <div
                  style={{
                    position: 'absolute',
                    top: '-36px',
                    background: 'rgba(15, 23, 42, 0.95)',
                    border: '1px solid rgba(255,255,255,0.15)',
                    padding: '4px 8px',
                    borderRadius: '6px',
                    fontSize: '0.72rem',
                    color: '#fff',
                    whiteSpace: 'nowrap',
                    zIndex: 20,
                    boxShadow: '0 4px 12px rgba(0,0,0,0.4)',
                  }}
                >
                  Spend: ₹{item.spend?.toLocaleString('en-IN') || 0}
                </div>
              )}

              {/* Bars side by side */}
              <div style={{ display: 'flex', alignItems: 'flex-end', gap: '4px', width: '100%', justifyContent: 'center' }}>
                {/* Spend Bar */}
                <div
                  style={{
                    width: '45%',
                    maxWidth: '32px',
                    height: `${spendH}px`,
                    background: isHovered
                      ? 'linear-gradient(180deg, #818cf8 0%, #6366f1 100%)'
                      : 'linear-gradient(180deg, rgba(99,102,241,0.85) 0%, rgba(99,102,241,0.4) 100%)',
                    borderRadius: '4px 4px 0 0',
                    transition: 'all 0.2s',
                    boxShadow: isHovered ? '0 0 12px rgba(99,102,241,0.5)' : 'none',
                  }}
                />

                {/* Income Bar if any */}
                {incomeH > 0 && (
                  <div
                    style={{
                      width: '45%',
                      maxWidth: '32px',
                      height: `${incomeH}px`,
                      background: 'linear-gradient(180deg, #34d399 0%, #059669 100%)',
                      borderRadius: '4px 4px 0 0',
                      transition: 'all 0.2s',
                    }}
                  />
                )}
              </div>

              {/* Bottom Label */}
              <span
                style={{
                  position: 'absolute',
                  bottom: '-22px',
                  fontSize: '0.72rem',
                  color: isHovered ? '#fff' : '#94a3b8',
                  fontWeight: isHovered ? 700 : 500,
                  whiteSpace: 'nowrap',
                }}
              >
                {item.month_label ? item.month_label.split(' ')[0] : item.month_key}
              </span>
            </div>
          );
        })}
      </div>

      {/* Legend */}
      <div style={{ display: 'flex', gap: '16px', marginTop: '14px', fontSize: '0.75rem', color: '#94a3b8' }}>
        <div style={{ display: 'flex', alignItems: 'center', gap: '6px' }}>
          <span style={{ width: '8px', height: '8px', borderRadius: '2px', background: '#6366f1' }}></span>
          Spend Outflow
        </div>
        <div style={{ display: 'flex', alignItems: 'center', gap: '6px' }}>
          <span style={{ width: '8px', height: '8px', borderRadius: '2px', background: '#34d399' }}></span>
          Income Inflow
        </div>
      </div>
    </div>
  );
}
