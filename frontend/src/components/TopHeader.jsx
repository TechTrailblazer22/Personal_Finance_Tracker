import React from 'react';
import { RefreshCw, Radio, Shield } from 'lucide-react';
import { useAuth } from '../auth/AuthProvider';

export default function TopHeader({ title, subtitle, onRefresh, isRefreshing, onOpenProfile }) {
  const { user } = useAuth();
  const todayStr = new Intl.DateTimeFormat('en-US', {
    weekday: 'short',
    month: 'short',
    day: 'numeric',
  }).format(new Date());

  return (
    <header className="top-header">
      <div className="page-info">
        <div style={{ display: 'flex', alignItems: 'center', gap: '12px' }}>
          <h1>{title}</h1>
          <div className="live-pulse-badge" title="Live background polling active">
            <span className="live-dot" />
            <span>LIVE SYNC</span>
          </div>
        </div>
        <p>{subtitle}</p>
      </div>

      <div className="header-actions">
        <div style={{ fontSize: '0.8rem', color: '#94a3b8', fontWeight: 500, marginRight: '4px' }}>
          📅 {todayStr}
        </div>
        <button
          className="btn btn-secondary btn-icon"
          onClick={onRefresh}
          title="Refresh Dashboard"
        >
          <RefreshCw size={15} className={isRefreshing ? 'spin-anim' : ''} />
        </button>

        {user && (
          <button
            className="btn btn-secondary"
            onClick={onOpenProfile}
            style={{ padding: '4px 10px', gap: '8px', borderRadius: '9999px', background: 'rgba(30, 41, 59, 0.6)' }}
            title="Account & Security"
          >
            <img
              src={user.picture || 'https://api.dicebear.com/7.x/avataaars/svg?seed=Aditya'}
              alt={user.name}
              style={{ width: '22px', height: '22px', borderRadius: '50%', objectFit: 'cover' }}
            />
            <span style={{ fontSize: '0.78rem', fontWeight: 600, color: '#f1f5f9' }}>
              {user.name?.split(' ')[0] || 'Profile'}
            </span>
          </button>
        )}
      </div>
    </header>
  );
}
