import React, { useState, useEffect } from 'react';
import CardsCountedNote from '../components/CardsCountedNote';
import {
  Smartphone,
  Mail,
  MessageSquareText,
  Zap,
  BarChart3,
  RefreshCw
} from 'lucide-react';
import SourceBadge from '../components/SourceBadge';
import { SkeletonCard, SkeletonTable } from '../components/Skeleton';
import { api } from '../api';
import { matchesChannelTab } from '../utils/channels';

export default function ChannelBreakdown({ onShowToast, refreshKey }) {
  const [channelData, setChannelData] = useState(null);
  const [allTransactions, setAllTransactions] = useState([]);
  const [loading, setLoading] = useState(true);

  // View state
  const [timeframe, setTimeframe] = useState('monthly'); // 'monthly' | 'weekly'
  const [selectedPeriod, setSelectedPeriod] = useState('all'); // 'all' or period string
  const [activeChannelTab, setActiveChannelTab] = useState('all'); // 'all' | 'email' | 'sms' | 'notification' | 'unified'

  const loadData = async (silent = false) => {
    try {
      if (silent !== true) setLoading(true);
      const [analytics, txns] = await Promise.all([
        api.getChannelAnalytics(),
        api.getTransactions({ limit: 500 }),
      ]);
      setChannelData(analytics);
      // The server's totals leave credit-card purchases out when the user counts cards at bill payment; the record
      // list below them must agree with those totals
      const leaveCardsOut = analytics?.cards_counted === 'at_payment';
      setAllTransactions((txns.items || []).filter((t) => !(leaveCardsOut && t.is_card)));
    } catch (err) {
      if (silent !== true) onShowToast?.(`Error fetching channel analytics: ${err.message}`, 'error');
    } finally {
      if (silent !== true) setLoading(false);
    }
  };

  useEffect(() => {
    loadData(refreshKey > 0 && channelData !== null); // a change on the server reloads quietly
  }, [refreshKey]);

  if (loading) {
    return (
      <div className="page-container page-transition-wrapper">
        <div className="kpi-grid" style={{ marginBottom: '24px' }}>
          <SkeletonCard />
          <SkeletonCard />
          <SkeletonCard />
          <SkeletonCard />
        </div>
        <div className="panel" style={{ padding: 0, overflow: 'hidden' }}>
          <SkeletonTable rows={6} columns={7} />
        </div>
      </div>
    );
  }

  const { summary = {}, monthly_records = [], weekly_records = [], available_months = [], available_weeks = [] } = channelData || {};

  const currentRecords = timeframe === 'monthly' ? monthly_records : weekly_records;
  const availablePeriods = timeframe === 'monthly' ? available_months : available_weeks;

  // Compute period metrics
  let periodEmailSpend = 0;
  let periodNotifSpend = 0;
  let periodUnifiedSpend = 0;
  let periodSmsSpend = 0;
  let periodEmailCount = 0;
  let periodNotifCount = 0;
  let periodUnifiedCount = 0;
  let periodSmsCount = 0;

  if (selectedPeriod === 'all') {
    periodEmailSpend = summary.email_spend || 0;
    periodNotifSpend = summary.notif_spend || 0;
    periodUnifiedSpend = summary.unified_spend || 0;
    periodSmsSpend = summary.sms_spend || 0;
    periodEmailCount = summary.email_count || 0;
    periodNotifCount = summary.notif_count || 0;
    periodUnifiedCount = summary.unified_count || 0;
    periodSmsCount = summary.sms_count || 0;
  } else {
    const matched = currentRecords.find(r => r.period === selectedPeriod);
    if (matched) {
      periodEmailSpend = matched.email_spend || 0;
      periodNotifSpend = matched.notif_spend || 0;
      periodUnifiedSpend = matched.unified_spend || 0;
      periodSmsSpend = matched.sms_spend || 0;
      periodEmailCount = matched.email_count || 0;
      periodNotifCount = matched.notif_count || 0;
      periodUnifiedCount = matched.unified_count || 0;
      periodSmsCount = matched.sms_count || 0;
    }
  }

  const totalPeriodSpend = periodEmailSpend + periodNotifSpend + periodSmsSpend;
  const share = (spend) => (totalPeriodSpend > 0 ? Math.round((spend / totalPeriodSpend) * 100) : 0);
  const emailShare = share(periodEmailSpend);
  const notifShare = share(periodNotifSpend);
  const smsShare = share(periodSmsSpend);
  const primaryChannel = [
    ['✉️ Gmail Sync', periodEmailSpend],
    ['📱 Mobile Push', periodNotifSpend],
    ['💬 SMS', periodSmsSpend],
  ].reduce((best, next) => (next[1] > best[1] ? next : best))[0];

  // Filter individual transactions list based on timeframe, selectedPeriod, and activeChannelTab
  const filteredTransactions = allTransactions.filter(t => {
    // 1. Period match
    if (selectedPeriod !== 'all') {
      const pKey = timeframe === 'monthly' ? t.month_key : t.week_key;
      if (pKey !== selectedPeriod) return false;
    }

    // 2. Channel match (the server's own rules, so every row sits under the card that counted it)
    return matchesChannelTab(activeChannelTab, t.sources);
  });

  return (
    <div className="page-container">
      <CardsCountedNote mode={channelData?.cards_counted} />
      {/* View Control Header */}
      <div className="panel" style={{ padding: '18px 24px', marginBottom: '22px' }}>
        <div style={{ display: 'flex', alignItems: 'center', justifyContent: 'space-between', flexWrap: 'wrap', gap: '16px' }}>
          {/* Timeframe Toggle: Monthly vs Weekly */}
          <div style={{ display: 'flex', alignItems: 'center', gap: '12px' }}>
            <span style={{ fontSize: '0.8rem', fontWeight: 700, color: '#94a3b8', textTransform: 'uppercase' }}>
              Granularity:
            </span>
            <div className="tabs-header">
              <button
                className={`tab-btn ${timeframe === 'monthly' ? 'active' : ''}`}
                onClick={() => { setTimeframe('monthly'); setSelectedPeriod('all'); }}
              >
                📅 Monthly Records
              </button>
              <button
                className={`tab-btn ${timeframe === 'weekly' ? 'active' : ''}`}
                onClick={() => { setTimeframe('weekly'); setSelectedPeriod('all'); }}
              >
                📆 Weekly Records
              </button>
            </div>
          </div>

          {/* Period Selector Dropdown */}
          <div style={{ display: 'flex', alignItems: 'center', gap: '10px' }}>
            <span style={{ fontSize: '0.8rem', color: '#94a3b8', fontWeight: 600 }}>Period:</span>
            <select
              className="form-select"
              value={selectedPeriod}
              onChange={e => setSelectedPeriod(e.target.value)}
              style={{ minWidth: '160px' }}
            >
              <option value="all">All {timeframe === 'monthly' ? 'Months' : 'Weeks'} Aggregate</option>
              {availablePeriods.map(p => {
                const rec = currentRecords.find(r => r.period === p);
                return (
                  <option key={p} value={p}>
                    {rec ? rec.period_label : p}
                  </option>
                );
              })}
            </select>

            <button className="btn btn-secondary btn-icon" onClick={() => loadData()} title="Refresh">
              <RefreshCw size={15} />
            </button>
          </div>
        </div>
      </div>

      {/* KPI Cards: Side-by-Side Channels Comparison */}
      <div className="kpi-grid" style={{ marginBottom: '24px' }}>
        {/* Gmail Sync Card */}
        <div className="metric-card" style={{ borderColor: 'rgba(56, 189, 248, 0.3)' }}>
          <div className="metric-top">
            <span className="metric-label" style={{ color: '#7dd3fc' }}>✉️ Gmail Ingestion</span>
            <div className="metric-icon-box" style={{ background: 'rgba(56, 189, 248, 0.15)', color: '#38bdf8' }}>
              <Mail size={18} />
            </div>
          </div>
          <div className="metric-val" style={{ color: '#38bdf8' }}>
            ₹{periodEmailSpend.toLocaleString('en-IN', { minimumFractionDigits: 2 })}
          </div>
          <div className="metric-subtitle">
            <span>{periodEmailCount} transactions • {emailShare}% volume</span>
          </div>
        </div>

        {/* Mobile Notification Card */}
        <div className="metric-card" style={{ borderColor: 'rgba(167, 139, 250, 0.3)' }}>
          <div className="metric-top">
            <span className="metric-label" style={{ color: '#c084fc' }}>📱 Mobile Push Ingestion</span>
            <div className="metric-icon-box" style={{ background: 'rgba(139, 92, 246, 0.15)', color: '#a78bfa' }}>
              <Smartphone size={18} />
            </div>
          </div>
          <div className="metric-val" style={{ color: '#a78bfa' }}>
            ₹{periodNotifSpend.toLocaleString('en-IN', { minimumFractionDigits: 2 })}
          </div>
          <div className="metric-subtitle">
            <span>{periodNotifCount} transactions • {notifShare}% volume</span>
          </div>
        </div>

        {/* SMS Import Card */}
        <div className="metric-card" style={{ borderColor: 'rgba(34, 197, 94, 0.3)' }}>
          <div className="metric-top">
            <span className="metric-label" style={{ color: '#86efac' }}>💬 SMS Import</span>
            <div className="metric-icon-box" style={{ background: 'rgba(34, 197, 94, 0.15)', color: '#4ade80' }}>
              <MessageSquareText size={18} />
            </div>
          </div>
          <div className="metric-val" style={{ color: '#4ade80' }}>
            ₹{periodSmsSpend.toLocaleString('en-IN', { minimumFractionDigits: 2 })}
          </div>
          <div className="metric-subtitle">
            <span>{periodSmsCount} transactions • {smsShare}% volume</span>
          </div>
        </div>

        {/* Unified Deduplicated Card */}
        <div className="metric-card" style={{ borderColor: 'rgba(16, 185, 129, 0.3)' }}>
          <div className="metric-top">
            <span className="metric-label" style={{ color: '#6ee7b7' }}>⚡ Cross-Source Unified</span>
            <div className="metric-icon-box" style={{ background: 'rgba(16, 185, 129, 0.15)', color: '#34d399' }}>
              <Zap size={18} />
            </div>
          </div>
          <div className="metric-val" style={{ color: '#34d399' }}>
            ₹{periodUnifiedSpend.toLocaleString('en-IN', { minimumFractionDigits: 2 })}
          </div>
          <div className="metric-subtitle">
            <span>{periodUnifiedCount} cross-matched in both channels</span>
          </div>
        </div>

        {/* Primary Channel Card */}
        <div className="metric-card" style={{ borderColor: 'rgba(245, 158, 11, 0.3)' }}>
          <div className="metric-top">
            <span className="metric-label" style={{ color: '#fbbf24' }}>Primary Channel</span>
            <div className="metric-icon-box" style={{ background: 'rgba(245, 158, 11, 0.15)', color: '#f59e0b' }}>
              <BarChart3 size={18} />
            </div>
          </div>
          <div className="metric-val" style={{ fontSize: '1.25rem', color: '#fbbf24' }}>
            {primaryChannel}
          </div>
          <div className="metric-subtitle">
            <span>Highest ingested volume this period</span>
          </div>
        </div>
      </div>

      {/* Comparative Bar Chart Visualizer */}
      <div className="panel" style={{ marginBottom: '24px' }}>
        <div className="panel-header">
          <div>
            <span className="panel-title">📊 Channel Comparison ({timeframe === 'monthly' ? 'Monthly' : 'Weekly'})</span>
            <p style={{ fontSize: '0.76rem', color: '#64748b', marginTop: '2px' }}>
              Side-by-side spend volume captured via Gmail Sync, SMS Import and Mobile Push Notifications
            </p>
          </div>
        </div>

        {currentRecords.length === 0 ? (
          <div style={{ padding: '36px', textAlign: 'center', color: '#64748b' }}>
            No records for this timeframe.
          </div>
        ) : (
          <div style={{ height: '220px', display: 'flex', alignItems: 'flex-end', gap: '20px', padding: '16px 8px 30px 8px', borderBottom: '1px solid rgba(255,255,255,0.08)', position: 'relative' }}>
            {currentRecords.slice(0, 8).map((rec) => {
              const maxS = Math.max(...currentRecords.map(r => Math.max(r.email_spend || 0, r.notif_spend || 0, r.sms_spend || 0, 100)), 500);
              const emailH = Math.max(6, ((rec.email_spend || 0) / maxS) * 160);
              const notifH = Math.max(6, ((rec.notif_spend || 0) / maxS) * 160);
              const smsH = Math.max(6, ((rec.sms_spend || 0) / maxS) * 160);

              return (
                <div key={rec.period} style={{ flex: 1, display: 'flex', flexDirection: 'column', alignItems: 'center', height: '100%', justifyContent: 'flex-end', position: 'relative' }}>
                  <div style={{ display: 'flex', alignItems: 'flex-end', gap: '6px', width: '100%', justifyContent: 'center' }}>
                    {/* Gmail bar */}
                    <div
                      style={{
                        width: '36%',
                        maxWidth: '28px',
                        height: `${emailH}px`,
                        background: 'linear-gradient(180deg, #38bdf8 0%, rgba(56,189,248,0.4) 100%)',
                        borderRadius: '4px 4px 0 0',
                        boxShadow: '0 0 10px rgba(56,189,248,0.25)',
                      }}
                      title={`Gmail: ₹${rec.email_spend}`}
                    />
                    {/* Mobile Push bar */}
                    <div
                      style={{
                        width: '36%',
                        maxWidth: '28px',
                        height: `${notifH}px`,
                        background: 'linear-gradient(180deg, #a78bfa 0%, rgba(167,139,250,0.4) 100%)',
                        borderRadius: '4px 4px 0 0',
                        boxShadow: '0 0 10px rgba(167,139,250,0.25)',
                      }}
                      title={`Mobile Push: ₹${rec.notif_spend}`}
                    />
                    {/* SMS bar */}
                    <div
                      style={{
                        width: '36%',
                        maxWidth: '28px',
                        height: `${smsH}px`,
                        background: 'linear-gradient(180deg, #4ade80 0%, rgba(74,222,128,0.4) 100%)',
                        borderRadius: '4px 4px 0 0',
                        boxShadow: '0 0 10px rgba(74,222,128,0.25)',
                      }}
                      title={`SMS: ₹${rec.sms_spend || 0}`}
                    />
                  </div>
                  <span style={{ position: 'absolute', bottom: '-24px', fontSize: '0.72rem', color: '#94a3b8', whiteSpace: 'nowrap' }}>
                    {rec.period_label.split(' ')[0]}
                  </span>
                </div>
              );
            })}
          </div>
        )}

        <div style={{ display: 'flex', gap: '20px', marginTop: '16px', fontSize: '0.78rem' }}>
          <div style={{ display: 'flex', alignItems: 'center', gap: '6px', color: '#38bdf8' }}>
            <span style={{ width: '10px', height: '10px', borderRadius: '3px', background: '#38bdf8' }}></span>
            ✉️ Gmail Sync Spend
          </div>
          <div style={{ display: 'flex', alignItems: 'center', gap: '6px', color: '#a78bfa' }}>
            <span style={{ width: '10px', height: '10px', borderRadius: '3px', background: '#a78bfa' }}></span>
            📱 Mobile Push Notification Spend
          </div>
          <div style={{ display: 'flex', alignItems: 'center', gap: '6px', color: '#4ade80' }}>
            <span style={{ width: '10px', height: '10px', borderRadius: '3px', background: '#4ade80' }}></span>
            💬 SMS Import Spend
          </div>
        </div>
      </div>

      {/* Individual Segmented Records Table */}
      <div className="panel">
        <div className="panel-header">
          <div>
            <span className="panel-title">📋 Individual Ingestion Records</span>
            <p style={{ fontSize: '0.76rem', color: '#64748b' }}>
              Showing {filteredTransactions.length} individual items for {selectedPeriod === 'all' ? 'All-Time' : selectedPeriod}
            </p>
          </div>

          {/* Segment Selector Tabs */}
          <div className="tabs-header">
            <button
              className={`tab-btn ${activeChannelTab === 'all' ? 'active' : ''}`}
              onClick={() => setActiveChannelTab('all')}
            >
              All Records ({allTransactions.length})
            </button>
            <button
              className={`tab-btn ${activeChannelTab === 'email' ? 'active' : ''}`}
              onClick={() => setActiveChannelTab('email')}
            >
              ✉️ Gmail Only
            </button>
            <button
              className={`tab-btn ${activeChannelTab === 'sms' ? 'active' : ''}`}
              onClick={() => setActiveChannelTab('sms')}
            >
              💬 SMS Only
            </button>
            <button
              className={`tab-btn ${activeChannelTab === 'notification' ? 'active' : ''}`}
              onClick={() => setActiveChannelTab('notification')}
            >
              📱 Mobile Push Only
            </button>
            <button
              className={`tab-btn ${activeChannelTab === 'unified' ? 'active' : ''}`}
              onClick={() => setActiveChannelTab('unified')}
            >
              ⚡ Unified (Both)
            </button>
          </div>
        </div>

        {filteredTransactions.length === 0 ? (
          <div style={{ padding: '36px', textAlign: 'center', color: '#64748b' }}>
            No transaction records found matching this channel segment.
          </div>
        ) : (
          <div className="table-wrapper">
            <table className="data-table">
              <thead>
                <tr>
                  <th>Date</th>
                  <th>Merchant / Payee</th>
                  <th>Ingestion Channel</th>
                  <th>Category</th>
                  <th>Account</th>
                  <th>UPI / Reference</th>
                  <th style={{ textAlign: 'right' }}>Amount</th>
                </tr>
              </thead>
              <tbody>
                {filteredTransactions.map((tx) => (
                  <tr key={tx.id}>
                    <td style={{ color: '#94a3b8', fontFamily: 'var(--font-mono)', fontSize: '0.8rem', whiteSpace: 'nowrap' }}>
                      {tx.display_date}
                      {tx.time && <span style={{ color: '#cbd5e1' }}> · {tx.time}</span>}
                    </td>
                    <td style={{ fontWeight: 600, color: '#f8fafc' }}>
                      {tx.merchant}
                    </td>
                    <td>
                      <SourceBadge badgeText={tx.source_badge} />
                    </td>
                    <td>
                      <span className="badge" style={{ background: 'rgba(255,255,255,0.06)', color: '#cbd5e1' }}>
                        {tx.category}
                      </span>
                    </td>
                    <td style={{ color: '#64748b', fontFamily: 'var(--font-mono)' }}>
                      •••• {tx.account_last4}
                    </td>
                    <td style={{ color: '#64748b', fontFamily: 'var(--font-mono)', fontSize: '0.78rem' }}>
                      {tx.upi_ref || '----'}
                    </td>
                    <td style={{ textAlign: 'right', fontWeight: 700, color: '#fff' }}>
                      ₹{Number(tx.amount).toFixed(2)}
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
