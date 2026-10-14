import React from 'react';

export function Skeleton({ width = '100%', height = '16px', borderRadius = 'var(--radius-sm)', className = '', style = {} }) {
  return (
    <div
      className={`skeleton-shimmer ${className}`}
      style={{
        width,
        height,
        borderRadius,
        ...style,
      }}
    />
  );
}

export function SkeletonCard() {
  return (
    <div className="metric-card skeleton-card-wrapper">
      <div className="metric-top">
        <Skeleton width="110px" height="14px" />
        <Skeleton width="32px" height="32px" borderRadius="var(--radius-sm)" />
      </div>
      <div style={{ marginTop: '10px', marginBottom: '8px' }}>
        <Skeleton width="160px" height="32px" />
      </div>
      <Skeleton width="130px" height="12px" />
    </div>
  );
}

export function SkeletonTable({ rows = 5, columns = 6 }) {
  return (
    <div className="table-wrapper" style={{ border: 'none' }}>
      <table className="data-table">
        <thead>
          <tr>
            {Array.from({ length: columns }).map((_, i) => (
              <th key={i}>
                <Skeleton width={i === columns - 1 ? '70px' : '90px'} height="12px" />
              </th>
            ))}
          </tr>
        </thead>
        <tbody>
          {Array.from({ length: rows }).map((_, rIdx) => (
            <tr key={rIdx}>
              {Array.from({ length: columns }).map((_, cIdx) => (
                <td key={cIdx} style={{ textAlign: cIdx === columns - 1 ? 'right' : 'left' }}>
                  <Skeleton
                    width={
                      cIdx === 0 ? '70px' :
                      cIdx === 1 ? '140px' :
                      cIdx === columns - 1 ? '60px' : '85px'
                    }
                    height="14px"
                    style={{ marginLeft: cIdx === columns - 1 ? 'auto' : '0' }}
                  />
                </td>
              ))}
            </tr>
          ))}
        </tbody>
      </table>
    </div>
  );
}

export function SkeletonChart({ height = 200 }) {
  return (
    <div style={{ height: `${height}px`, width: '100%', display: 'flex', alignItems: 'flex-end', gap: '16px', padding: '20px 10px' }}>
      {Array.from({ length: 7 }).map((_, i) => {
        const heights = ['40%', '65%', '30%', '85%', '50%', '95%', '70%'];
        return (
          <div key={i} style={{ flex: 1, height: '100%', display: 'flex', alignItems: 'flex-end' }}>
            <Skeleton width="100%" height={heights[i]} borderRadius="6px 6px 0 0" />
          </div>
        );
      })}
    </div>
  );
}

export default Skeleton;
