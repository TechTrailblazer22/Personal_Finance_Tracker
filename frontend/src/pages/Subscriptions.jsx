import React, { useState, useEffect } from 'react';
import { Repeat, AlertTriangle, RefreshCw, WifiOff } from 'lucide-react';
import EmptyState from '../components/EmptyState';
import { SkeletonTable } from '../components/Skeleton';
import { useCountUp } from '../hooks/useCountUp';
import { inr } from '../utils/money';
import { api } from '../api';
import { useRefreshOn } from '../hooks/useRefreshOn';
import '../dashboard.css';

export default function Subscriptions({ refreshKey }) {
  const [data, setData] = useState({ items: [], total_monthly: 0 });
  const [loading, setLoading] = useState(true);
  const [loadError, setLoadError] = useState('');

  const items = data.items || [];
  const active = items.filter((s) => s.is_active);
  const animatedMonthly = useCountUp(data.total_monthly || 0, 800, 2);

  const loadSubscriptions = async (silent = false) => {
    try {
      if (silent !== true) setLoading(true);
      setLoadError('');
      setData(await api.getSubscriptions());
    } catch (err) {
      setLoadError(err?.message || 'The server could not be reached.');
    } finally {
      setLoading(false);
    }
  };

  useEffect(() => {
    loadSubscriptions();
  }, []);
  useRefreshOn(refreshKey, () => loadSubscriptions(true));

  return (
    <div className="page-container page-transition-wrapper">
      {/* Top Stats */}
      <div className="kpi-grid" style={{ marginBottom: '24px' }}>
        <div className="metric-card">
          <div className="metric-top">
            <span className="metric-label">Monthly Subscription Burn</span>
            <div className="metric-icon-box" style={{ background: 'var(--primary-bg)', color: 'var(--primary-light)' }}>
              <Repeat size={18} />
            </div>
          </div>
          <div className="metric-val">
            ₹{animatedMonthly.toLocaleString('en-IN', { minimumFractionDigits: 2, maximumFractionDigits: 2 })}
          </div>
          <div className="metric-subtitle">
            <span>{active.length} active recurring service{active.length === 1 ? '' : 's'}</span>
          </div>
        </div>

        <div className="metric-card">
          <div className="metric-top">
            <span className="metric-label">Price Hike Watch</span>
            <div className="metric-icon-box" style={{ background: 'var(--amber-bg)', color: 'var(--amber-light)' }}>
              <AlertTriangle size={18} />
            </div>
          </div>
          <div className="metric-val" style={{ color: 'var(--amber-light)' }}>
            {active.filter((s) => s.price_hike_detected).length}
          </div>
          <div className="metric-subtitle">
            <span>Flagged rate increases</span>
          </div>
        </div>
      </div>

      {/* Subscriptions Table / Cards */}
      <div className="panel">
        <div className="panel-header">
          <div>
            <span className="panel-title">🔄 Subscriptions & Recurring Charges</span>
            <p style={{ fontSize: '0.76rem', color: '#64748b' }}>
              Found automatically: the same merchant charging about the same amount every month (or year)
            </p>
          </div>
          <button className="btn btn-secondary btn-icon" onClick={loadSubscriptions} title="Refresh" aria-label="Refresh subscriptions">
            <RefreshCw size={15} className={loading ? 'spin-anim' : ''} />
          </button>
        </div>

        {loadError && items.length > 0 && (
          <div className="dx-notice warn" role="alert" style={{ marginBottom: 12 }}>
            <div>Couldn't refresh just now, so this list may be out of date.</div>
            <button className="btn btn-secondary" onClick={loadSubscriptions}>Retry</button>
          </div>
        )}

        {loading && items.length === 0 ? (
          <div style={{ padding: '8px 12px' }}>
            <SkeletonTable rows={4} columns={6} />
          </div>
        ) : loadError && items.length === 0 ? (
          <EmptyState
            icon={WifiOff}
            iconColor="var(--rose-light)"
            iconBg="var(--rose-bg)"
            title="Couldn't load your subscriptions"
            description={`${loadError} If the server was asleep it can take up to a minute to wake up.`}
            actionText="Try again"
            onAction={loadSubscriptions}
          />
        ) : items.length === 0 ? (
          <EmptyState
            icon={Repeat}
            title="No recurring charges found yet"
            description="A charge counts once it has repeated at a steady monthly or yearly rhythm for about the same amount, for example Netflix or Spotify. Search your transactions to bring in recent ones; this page updates itself."
          />
        ) : (
          <div className="table-wrapper">
            <table className="data-table">
              <thead>
                <tr>
                  <th>Service / Merchant</th>
                  <th>Billing Frequency</th>
                  <th>Last Charge Date</th>
                  <th>Next Expected</th>
                  <th>Status</th>
                  <th style={{ textAlign: 'right' }}>Amount</th>
                </tr>
              </thead>
              <tbody>
                {items.map((s) => (
                  <tr key={s.id} style={s.is_active ? undefined : { opacity: 0.6 }}>
                    <td>
                      <div style={{ fontWeight: 600, color: '#f8fafc' }}>{s.merchant}</div>
                      {s.price_hike_detected && s.is_active && (
                        <div style={{ fontSize: '0.72rem', color: '#fb7185', display: 'flex', alignItems: 'center', gap: '4px', marginTop: '2px' }}>
                          <AlertTriangle size={12} />
                          Price hiked from {inr(s.previous_amount)}
                        </div>
                      )}
                    </td>
                    <td style={{ textTransform: 'capitalize', color: '#94a3b8' }}>{s.frequency}</td>
                    <td style={{ fontFamily: 'var(--font-mono)', color: '#cbd5e1' }}>{s.last_charge_date}</td>
                    <td style={{ fontFamily: 'var(--font-mono)', color: '#38bdf8' }}>{s.is_active ? s.next_expected_date : '----'}</td>
                    <td>
                      <span
                        className="badge"
                        style={s.is_active ? { background: 'rgba(16,185,129,0.15)', color: '#34d399' } : { background: 'rgba(255,255,255,0.08)', color: '#94a3b8' }}
                      >
                        {s.is_active ? 'Active' : 'Stopped'}
                      </span>
                    </td>
                    <td style={{ textAlign: 'right', fontWeight: 700, color: '#fff' }}>{inr(s.amount)}</td>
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
