import React from 'react';
import {
  LayoutDashboard,
  Receipt,
  Layers,
  Repeat,
  CalendarCheck,
  TrendingUp,
  Sparkles,
  BotMessageSquare,
  RefreshCw,
  Smartphone,
  ShieldCheck,
  CheckCircle2,
  Clock,
  AlertTriangle,
  Zap,
  LogOut,
  User,
  CalendarRange,
  PlusCircle,
  Users,
} from 'lucide-react';
import { useAuth } from '../auth/AuthProvider';

export default function Sidebar({
  activePage,
  setActivePage,
  listenerHealth,
  onSyncGmail,
  isSyncing,
  stats,
  onOpenProfile,
}) {
  const { user, logout } = useAuth();

  const financeNavItems = [
    { id: 'overview', label: 'Overview', icon: LayoutDashboard },
    { id: 'transactions', label: 'Transactions', icon: Receipt, badge: stats?.transactions },
    { id: 'payees', label: 'Payees', icon: Users },
    { id: 'spending', label: 'Spending Timeline', icon: CalendarRange, highlight: true },
    { id: 'channels', label: 'Channel Breakdown', icon: Layers },
    { id: 'subscriptions', label: 'Subscriptions', icon: Repeat },
    { id: 'bills', label: 'Bills & Due Dates', icon: CalendarCheck },
    { id: 'investments', label: 'Investments', icon: TrendingUp },
  ];

  const intelligenceNavItems = [
    { id: 'insights', label: 'AI Anomaly Insights', icon: Sparkles },
    { id: 'chat', label: 'Ask AI Assistant', icon: BotMessageSquare },
  ];

  const actionNavItems = [
    { id: 'add-transaction', label: 'Add Transaction', icon: PlusCircle },
  ];

  const getStatusBadge = () => {
    if (!listenerHealth) return { dot: 'idle', text: 'Connecting...', icon: Clock };
    if (listenerHealth.status === 'active') return { dot: 'active', text: 'Live Alerts Active', icon: CheckCircle2 };
    if (listenerHealth.status === 'idle') return { dot: 'idle', text: 'Idle • Listening', icon: Clock };
    return { dot: 'warning', text: 'Inactive (>7d)', icon: AlertTriangle };
  };

  const status = getStatusBadge();
  const isGoogle = user?.provider === 'google' || user?.sub?.includes('google');
  const isMicrosoft = user?.provider === 'microsoft' || user?.sub?.includes('windowslive');

  return (
    <aside className="sidebar">
      {/* Brand Header */}
      <div className="brand-section">
        <div className="brand-logo">
          <ShieldCheck size={22} />
        </div>
        <div>
          <div className="brand-title">Nexus Finance</div>
          <div className="brand-subtitle">AI Financial Intelligence</div>
        </div>
      </div>

      {/* Sync Button */}
      <button
        className="btn btn-primary"
        style={{ width: '100%', marginBottom: '18px', justifyContent: 'center' }}
        onClick={onSyncGmail}
        disabled={isSyncing}
      >
        <RefreshCw size={16} className={isSyncing ? 'spin-anim' : ''} />
        {isSyncing ? 'Syncing Gmail...' : 'Sync Gmail Now'}
      </button>

      {/* Navigation */}
      <nav className="nav-menu">
        <div className="nav-section-title">FINANCIAL CORE</div>
        {financeNavItems.map((item) => {
          const Icon = item.icon;
          const isActive = activePage === item.id;
          return (
            <div
              key={item.id}
              className={`nav-item ${isActive ? 'active' : ''}`}
              onClick={() => setActivePage(item.id)}
            >
              <Icon className="nav-icon" />
              <span>{item.label}</span>
              {item.badge !== undefined && (
                <span className="nav-badge" style={{ background: 'rgba(255,255,255,0.08)', color: '#cbd5e1' }}>
                  {item.badge}
                </span>
              )}
              {item.highlight && !isActive && (
                <span className="nav-badge" style={{ background: 'rgba(99,102,241,0.2)', color: '#a5b4fc' }}>
                  New
                </span>
              )}
            </div>
          );
        })}

        <div className="nav-section-title" style={{ marginTop: '12px' }}>AI INTELLIGENCE</div>
        {intelligenceNavItems.map((item) => {
          const Icon = item.icon;
          const isActive = activePage === item.id;
          return (
            <div
              key={item.id}
              className={`nav-item ${isActive ? 'active' : ''}`}
              onClick={() => setActivePage(item.id)}
            >
              <Icon className="nav-icon" />
              <span>{item.label}</span>
            </div>
          );
        })}

        <div className="nav-section-title" style={{ marginTop: '12px' }}>QUICK ACTIONS</div>
        {actionNavItems.map((item) => {
          const Icon = item.icon;
          const isActive = activePage === item.id;
          return (
            <div
              key={item.id}
              className={`nav-item ${isActive ? 'active' : ''}`}
              onClick={() => setActivePage(item.id)}
              style={{ color: '#34d399' }}
            >
              <Icon className="nav-icon" />
              <span>{item.label}</span>
            </div>
          );
        })}
      </nav>

      {/* Android Companion Listener Status */}
      <div className="listener-widget">
        <div className="listener-header">
          <span style={{ fontSize: '0.75rem', fontWeight: 600, color: '#94a3b8', display: 'flex', alignItems: 'center', gap: '6px' }}>
            <Smartphone size={14} /> Android Listener
          </span>
          <div className="status-indicator">
            <span className={`status-dot ${status.dot}`}></span>
          </div>
        </div>
        <div style={{ fontWeight: 700, fontSize: '0.8rem', color: status.dot === 'active' ? '#34d399' : '#818cf8', marginBottom: '4px' }}>
          {status.text}
        </div>
        <div className="listener-text">
          {listenerHealth?.last_seen_str ? `Last alert: ${listenerHealth.last_seen_str}` : 'Listening for UPI push notifications'}
        </div>
        {listenerHealth?.total_count !== undefined && (
          <div style={{ fontSize: '0.72rem', color: '#64748b', marginTop: '6px', display: 'flex', alignItems: 'center', gap: '5px' }}>
            <Zap size={12} style={{ color: '#34d399' }} />
            Captured: <b style={{ color: '#f8fafc' }}>{listenerHealth.total_count}</b> mobile alerts
          </div>
        )}
      </div>

      {/* User Identity Profile Card at bottom */}
      {user && (
        <div className="sidebar-user-card" onClick={onOpenProfile} title="View Security & Profile">
          <div className="sidebar-user-avatar-wrap">
            <img
              src={user.picture || 'https://api.dicebear.com/7.x/avataaars/svg?seed=Aditya'}
              alt={user.name}
              className="sidebar-user-avatar"
            />
            <span className={`provider-dot ${isGoogle ? 'google' : isMicrosoft ? 'microsoft' : 'sso'}`}></span>
          </div>
          <div className="sidebar-user-details">
            <div className="sidebar-user-name">{user.name}</div>
            <div className="sidebar-user-email">{user.email}</div>
          </div>
          <button
            className="sidebar-logout-btn"
            title="Sign Out"
            onClick={(e) => {
              e.stopPropagation();
              logout();
            }}
          >
            <LogOut size={15} />
          </button>
        </div>
      )}
    </aside>
  );
}
