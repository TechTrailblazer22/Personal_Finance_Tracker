import React, { useState, useEffect } from 'react';
import { TrendingUp, PieChart, RefreshCw } from 'lucide-react';
import EmptyState from '../components/EmptyState';
import { SkeletonTable } from '../components/Skeleton';
import { useCountUp } from '../hooks/useCountUp';
import { api } from '../api';
import { useRefreshOn } from '../hooks/useRefreshOn';

export default function Investments({ onShowToast, refreshKey }) {
  const [data, setData] = useState({ items: [], total_invested: 0 });
  const [loading, setLoading] = useState(true);

  const animatedInvested = useCountUp(data.total_invested || 0, 800, 2);

  const loadInvestments = async (silent = false) => {
    try {
      if (silent !== true) setLoading(true);
      const res = await api.getInvestments();
      setData(res);
    } catch (err) {
      onShowToast?.(`Error loading investments: ${err.message}`, 'error');
    } finally {
      setLoading(false);
    }
  };

  useEffect(() => {
    loadInvestments();
  }, []);
  useRefreshOn(refreshKey, () => loadInvestments(true));

  return (
    <div className="page-container page-transition-wrapper">
      {/* KPI Cards */}
      <div className="kpi-grid" style={{ marginBottom: '24px' }}>
        <div className="metric-card">
          <div className="metric-top">
            <span className="metric-label">Total Portfolio Invested</span>
            <div className="metric-icon-box" style={{ background: 'var(--emerald-bg)', color: 'var(--emerald-light)' }}>
              <TrendingUp size={18} />
            </div>
          </div>
          <div className="metric-val" style={{ color: 'var(--emerald-light)' }}>
            ₹{animatedInvested.toLocaleString('en-IN', { minimumFractionDigits: 2, maximumFractionDigits: 2 })}
          </div>
          <div className="metric-subtitle">
            <span>Cumulative recorded SIP & lumpsum investments</span>
          </div>
        </div>

        <div className="metric-card">
          <div className="metric-top">
            <span className="metric-label">Active Orders & Folios</span>
            <div className="metric-icon-box" style={{ background: 'var(--primary-bg)', color: 'var(--primary-light)' }}>
              <PieChart size={18} />
            </div>
          </div>
          <div className="metric-val">
            {data.items?.length || 0}
          </div>
          <div className="metric-subtitle">
            <span>Recorded investment activities</span>
          </div>
        </div>
      </div>

      {/* Investments Table */}
      <div className="panel">
        <div className="panel-header">
          <div>
            <span className="panel-title">📈 Mutual Funds & Broker Activity</span>
            <p style={{ fontSize: '0.76rem', color: '#64748b' }}>
              Extracted from Zerodha Coin, Groww, CAMS, KFintech, and MF Central statements
            </p>
          </div>
          <button className="btn btn-secondary btn-icon" onClick={loadInvestments} title="Refresh">
            <RefreshCw size={15} className={loading ? 'spin-anim' : ''} />
          </button>
        </div>

        {loading ? (
          <div style={{ padding: '8px 12px' }}>
            <SkeletonTable rows={4} columns={7} />
          </div>
        ) : data.items?.length === 0 ? (
          <EmptyState
            icon={TrendingUp}
            title="No investments tracked yet"
            description="SIP debits and Zerodha / Groww confirmation emails will be parsed and organized here as soon as transactions occur."
          />
        ) : (
          <div className="table-wrapper">
            <table className="data-table">
              <thead>
                <tr>
                  <th>Date</th>
                  <th>Institution / Broker</th>
                  <th>Investment Type</th>
                  <th>Units</th>
                  <th>NAV</th>
                  <th>Status</th>
                  <th style={{ textAlign: 'right' }}>Amount</th>
                </tr>
              </thead>
              <tbody>
                {data.items.map(inv => (
                  <tr key={inv.id}>
                    <td style={{ color: '#94a3b8', fontFamily: 'var(--font-mono)' }}>
                      {inv.date}
                    </td>
                    <td style={{ fontWeight: 600, color: '#f8fafc' }}>
                      {inv.institution}
                    </td>
                    <td style={{ color: '#38bdf8' }}>
                      {inv.investment_type}
                    </td>
                    <td style={{ color: '#94a3b8', fontFamily: 'var(--font-mono)' }}>
                      {inv.units || '----'}
                    </td>
                    <td style={{ color: '#94a3b8', fontFamily: 'var(--font-mono)' }}>
                      {inv.nav ? `₹${inv.nav}` : '----'}
                    </td>
                    <td>
                      <span className="badge badge-credit">
                        {inv.status.toUpperCase()}
                      </span>
                    </td>
                    <td style={{ textAlign: 'right', fontWeight: 700, color: '#fff' }}>
                      ₹{inv.amount.toLocaleString('en-IN', { minimumFractionDigits: 2 })}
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
