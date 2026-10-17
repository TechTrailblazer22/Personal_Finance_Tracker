import React from 'react';
import {
  TrendingDown,
  TrendingUp,
  Wallet,
  Clock,
  ArrowUpRight,
  ArrowDownRight,
  Smartphone,
  Mail,
  Zap,
  Receipt,
  CalendarDays,
  CalendarRange,
} from 'lucide-react';
import CategoryDonut from '../components/CategoryDonut';
import TrendChart from '../components/TrendChart';
import SourceBadge from '../components/SourceBadge';
import Sparkline from '../components/Sparkline';
import EmptyState from '../components/EmptyState';
import { SkeletonCard, SkeletonTable } from '../components/Skeleton';
import { useCountUp } from '../hooks/useCountUp';

export default function Overview({ overviewData, onNavigate, onSyncGmail, isSyncing }) {
  if (!overviewData) {
    return (
      <div className="page-container page-transition-wrapper">
        <div className="kpi-grid">
          <SkeletonCard />
          <SkeletonCard />
          <SkeletonCard />
          <SkeletonCard />
        </div>
        <div className="panel" style={{ padding: 0, overflow: 'hidden' }}>
          <SkeletonTable rows={5} columns={6} />
        </div>
      </div>
    );
  }

  const {
    kpis = {},
    channels = {},
    category_breakdown = [],
    monthly_trend = [],
    recent_transactions = []
  } = overviewData;

  const netBalance = kpis.net_balance || 0;
  const isNetPositive = netBalance >= 0;

  // Animated Count-Up Numbers
  const animatedSpend = useCountUp(kpis.month_spend || 0, 800, 2);
  const animatedInflow = useCountUp(kpis.month_inflow || 0, 800, 2);
  const animatedNet = useCountUp(Math.abs(netBalance), 800, 2);
  const animatedBills = useCountUp(kpis.pending_bills || 0, 600, 0);
  const animatedWeekSpend = useCountUp(kpis.week_spend || 0, 700, 0);
  const animatedYearSpend = useCountUp(kpis.year_spend || 0, 1000, 0);

  // Derive sparkline points from monthly_trend or recent_transactions
  const spendSparkline = monthly_trend.length >= 2
    ? monthly_trend.map(t => Number(t.spend || 0))
    : [2000, 3500, 2800, 4200, 5100, 3900, kpis.month_spend || 4500];

  const inflowSparkline = monthly_trend.length >= 2
    ? monthly_trend.map(t => Number(t.inflow || t.spend * 1.2 || 0))
    : [4000, 4000, 4500, 5000, 5500, 5200, kpis.month_inflow || 6000];

  return (
    <div className="page-container page-transition-wrapper">
      {/* KPI Cards Row */}
      <div className="kpi-grid">
        {/* Metric 1: Monthly Spend */}
        <div className="metric-card">
          <div className="metric-top">
            <span className="metric-label">This Month's Spend</span>
            <div className="metric-icon-box" style={{ background: 'var(--rose-bg)', color: 'var(--rose-light)' }}>
              <TrendingDown size={18} />
            </div>
          </div>
          <div style={{ display: 'flex', alignItems: 'flex-end', justifyContent: 'space-between', gap: '8px' }}>
            <div className="metric-val">
              ₹{animatedSpend.toLocaleString('en-IN', { minimumFractionDigits: 2, maximumFractionDigits: 2 })}
            </div>
            <Sparkline data={spendSparkline} color="var(--rose)" id="spend" />
          </div>
          <div className="metric-subtitle">
            <span>{kpis.expense_count || 0} expense transactions</span>
          </div>
        </div>

        {/* Metric 2: Monthly Inflow */}
        <div className="metric-card">
          <div className="metric-top">
            <span className="metric-label">This Month's Inflow</span>
            <div className="metric-icon-box" style={{ background: 'var(--emerald-bg)', color: 'var(--emerald-light)' }}>
              <TrendingUp size={18} />
            </div>
          </div>
          <div style={{ display: 'flex', alignItems: 'flex-end', justifyContent: 'space-between', gap: '8px' }}>
            <div className="metric-val" style={{ color: 'var(--emerald-light)' }}>
              ₹{animatedInflow.toLocaleString('en-IN', { minimumFractionDigits: 2, maximumFractionDigits: 2 })}
            </div>
            <Sparkline data={inflowSparkline} color="var(--emerald)" id="inflow" />
          </div>
          <div className="metric-subtitle">
            <span>Salary & credits received</span>
          </div>
        </div>

        {/* Metric 3: Net Balance */}
        <div className="metric-card">
          <div className="metric-top">
            <span className="metric-label">Net Balance</span>
            <div
              className="metric-icon-box"
              style={{
                background: isNetPositive ? 'var(--cyan-bg)' : 'var(--rose-bg)',
                color: isNetPositive ? 'var(--cyan)' : 'var(--rose-light)',
              }}
            >
              <Wallet size={18} />
            </div>
          </div>
          <div style={{ display: 'flex', alignItems: 'flex-end', justifyContent: 'space-between', gap: '8px' }}>
            <div className="metric-val" style={{ color: isNetPositive ? 'var(--cyan)' : 'var(--rose-light)' }}>
              {isNetPositive ? '' : '-'}₹{animatedNet.toLocaleString('en-IN', { minimumFractionDigits: 2, maximumFractionDigits: 2 })}
            </div>
            <Sparkline
              data={isNetPositive ? [100, 150, 140, 200, 260, 310] : [300, 250, 210, 180, 140, 90]}
              color={isNetPositive ? 'var(--cyan)' : 'var(--rose)'}
              id="net"
            />
          </div>
          <div className="metric-subtitle">
            <span>Inflow minus Outflow</span>
          </div>
        </div>

        {/* Metric 4: Pending Bills */}
        <div className="metric-card">
          <div className="metric-top">
            <span className="metric-label">Pending Bills</span>
            <div className="metric-icon-box" style={{ background: 'var(--amber-bg)', color: 'var(--amber-light)' }}>
              <Clock size={18} />
            </div>
          </div>
          <div style={{ display: 'flex', alignItems: 'flex-end', justifyContent: 'space-between', gap: '8px' }}>
            <div className="metric-val" style={{ color: 'var(--amber-light)' }}>
              {animatedBills}
            </div>
            <button
              className="btn btn-secondary"
              style={{ fontSize: '0.72rem', padding: '4px 10px', height: 'fit-content' }}
              onClick={() => onNavigate('bills')}
            >
              Review Bills →
            </button>
          </div>
          <div className="metric-subtitle">
            <span>Upcoming due reminders</span>
          </div>
        </div>

        {/* Metric 5: This Week's Spend */}
        <div className="metric-card">
          <div className="metric-top">
            <span className="metric-label">This Week's Spend</span>
            <div className="metric-icon-box" style={{ background: 'rgba(245,158,11,0.12)', color: '#fbbf24' }}>
              <CalendarDays size={18} />
            </div>
          </div>
          <div className="metric-val" style={{ color: '#fbbf24' }}>
            ₹{animatedWeekSpend.toLocaleString('en-IN')}
          </div>
          <div className="metric-subtitle">
            <span>7-day rolling window</span>
          </div>
        </div>

        {/* Metric 6: Year to Date Spend */}
        <div className="metric-card">
          <div className="metric-top">
            <span className="metric-label">Year to Date Spend</span>
            <div className="metric-icon-box" style={{ background: 'rgba(139,92,246,0.12)', color: '#a78bfa' }}>
              <CalendarRange size={18} />
            </div>
          </div>
          <div style={{ display: 'flex', alignItems: 'flex-end', justifyContent: 'space-between', gap: '8px' }}>
            <div className="metric-val" style={{ color: '#a78bfa' }}>
              ₹{animatedYearSpend.toLocaleString('en-IN')}
            </div>
            <button
              className="btn btn-secondary"
              style={{ fontSize: '0.72rem', padding: '4px 10px', height: 'fit-content' }}
              onClick={() => onNavigate('spending')}
            >
              Full Timeline →
            </button>
          </div>
          <div className="metric-subtitle">
            <span>Jan–{new Date().toLocaleString('en-IN', { month: 'short' })} {new Date().getFullYear()}</span>
          </div>
        </div>
      </div>

      {/* Ingestion Channels Quick Summary Bar */}
      <div className="panel" style={{ padding: '16px 20px', marginBottom: '24px' }}>
        <div style={{ display: 'flex', alignItems: 'center', justifyContent: 'space-between', flexWrap: 'wrap', gap: '12px' }}>
          <div style={{ display: 'flex', alignItems: 'center', gap: '8px' }}>
            <span style={{ fontSize: '0.8rem', fontWeight: 700, color: '#94a3b8', textTransform: 'uppercase', letterSpacing: '0.05em' }}>
              Data Ingestion Channels:
            </span>
          </div>

          <div style={{ display: 'flex', alignItems: 'center', gap: '12px', flexWrap: 'wrap' }}>
            <div
              className="channel-pill"
              style={{ background: 'rgba(139, 92, 246, 0.12)', borderColor: 'rgba(139, 92, 246, 0.3)', color: '#c084fc', cursor: 'pointer' }}
              onClick={() => onNavigate('channels')}
              title="Click to view mobile push & SMS records"
            >
              <Smartphone size={14} />
              <span><b>{channels.notification_count || 0}</b> via Mobile (Push & SMS)</span>
            </div>

            <div
              className="channel-pill"
              style={{ background: 'rgba(56, 189, 248, 0.12)', borderColor: 'rgba(56, 189, 248, 0.3)', color: '#7dd3fc', cursor: 'pointer' }}
              onClick={() => onNavigate('channels')}
              title="Click to view Gmail sync records"
            >
              <Mail size={14} />
              <span><b>{channels.email_count || 0}</b> via Gmail Sync</span>
            </div>

            <div
              className="channel-pill"
              style={{ background: 'rgba(16, 185, 129, 0.12)', borderColor: 'rgba(16, 185, 129, 0.3)', color: '#6ee7b7', cursor: 'pointer' }}
              onClick={() => onNavigate('channels')}
              title="Click to view cross-source unified records"
            >
              <Zap size={14} />
              <span><b>{channels.unified_count || 0}</b> Cross-Source Unified</span>
            </div>
          </div>
        </div>
      </div>

      {/* Charts Grid Row */}
      <div style={{ display: 'grid', gridTemplateColumns: 'repeat(auto-fit, minmax(360px, 1fr))', gap: '20px', marginBottom: '24px' }}>
        {/* Category Donut */}
        <div className="panel" style={{ margin: 0 }}>
          <div className="panel-header">
            <span className="panel-title">🍩 Category Breakdown</span>
            <span style={{ fontSize: '0.74rem', color: '#64748b' }}>Top expense buckets</span>
          </div>
          <CategoryDonut data={category_breakdown} />
        </div>

        {/* Spend Trend Chart */}
        <div className="panel" style={{ margin: 0 }}>
          <div className="panel-header">
            <span className="panel-title">📈 Spend Trend</span>
            <span style={{ fontSize: '0.74rem', color: '#64748b' }}>Monthly historical cashflow</span>
          </div>
          <TrendChart data={monthly_trend} height={190} />
        </div>
      </div>

      {/* Recent Transactions Panel */}
      <div className="panel">
        <div className="panel-header">
          <span className="panel-title">⚡ Recent Transactions</span>
          <button
            className="btn btn-secondary"
            style={{ fontSize: '0.76rem', padding: '6px 12px' }}
            onClick={() => onNavigate('transactions')}
          >
            View All Transactions →
          </button>
        </div>

        {recent_transactions.length === 0 ? (
          <EmptyState
            icon={Receipt}
            title="No transactions captured yet"
            description="Sync your Gmail inbox or trigger a UPI payment alert on your Android companion phone to start tracking."
            actionText="Sync Gmail Statements"
            onAction={onSyncGmail}
          />
        ) : (
          <div className="table-wrapper">
            <table className="data-table">
              <thead>
                <tr>
                  <th>Date</th>
                  <th>Merchant / Payee</th>
                  <th>Category</th>
                  <th>Channel Source</th>
                  <th>Account</th>
                  <th style={{ textAlign: 'right' }}>Amount</th>
                </tr>
              </thead>
              <tbody>
                {recent_transactions.map((tx) => (
                  <tr key={tx.id}>
                    <td style={{ color: '#94a3b8', fontFamily: 'var(--font-mono)', fontSize: '0.8rem' }}>
                      {tx.date}{tx.time ? ` · ${tx.time}` : ''}
                    </td>
                    <td style={{ fontWeight: 600, color: '#f8fafc' }}>
                      {tx.merchant}
                    </td>
                    <td>
                      <span className="badge" style={{ background: 'rgba(255,255,255,0.06)', color: '#cbd5e1' }}>
                        {tx.category}
                      </span>
                    </td>
                    <td>
                      <SourceBadge badgeText={tx.source_badge} />
                    </td>
                    <td style={{ color: '#64748b', fontFamily: 'var(--font-mono)' }}>
                      •••• {tx.account_last4}
                    </td>
                    <td style={{ textAlign: 'right', fontWeight: 700, color: tx.type === 'credit' ? '#34d399' : '#fff' }}>
                      {tx.type === 'credit' ? '+' : '-'}₹{Number(tx.amount).toFixed(2)}
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        )}
      </div>
    </div>
  );
}

