import React, { useState, useEffect } from 'react';
import { Repeat, AlertTriangle, CheckCircle2, RefreshCw, Calendar, TrendingUp } from 'lucide-react';
import EmptyState from '../components/EmptyState';
import { SkeletonCard, SkeletonTable } from '../components/Skeleton';
import { useCountUp } from '../hooks/useCountUp';
import { api } from '../api';

export default function Subscriptions({ onShowToast }) {
  const [data, setData] = useState({ items: [], total_monthly: 0 });
  const [loading, setLoading] = useState(true);

  const animatedMonthly = useCountUp(data.total_monthly || 0, 800, 2);

  const loadSubscriptions = async () => {
    try {
      setLoading(true);
      const res = await api.getSubscriptions();
      setData(res);
    } catch (err) {
      onShowToast?.(`Error loading subscriptions: ${err.message}`, 'error');
    } finally {
      setLoading(false);
    }
  };

  useEffect(() => {
    loadSubscriptions();
  }, []);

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
            <span>{data.items?.length || 0} active recurring services</span>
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
            {data.items?.filter(s => s.price_hike_detected).length || 0}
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
            <span className="panel-title">🔄 Active Subscriptions & Recurring Charges</span>
            <p style={{ fontSize: '0.76rem', color: '#64748b' }}>
              Automatically detected from monthly billing statements
            </p>
          </div>
          <button className="btn btn-secondary btn-icon" onClick={loadSubscriptions} title="Refresh">
            <RefreshCw size={15} className={loading ? 'spin-anim' : ''} />
          </button>
        </div>

        {loading ? (
          <div style={{ padding: '8px 12px' }}>
            <SkeletonTable rows={4} columns={6} />
          </div>
        ) : data.items?.length === 0 ? (
          <EmptyState
            icon={Repeat}
            title="No recurring subscriptions detected yet"
            description="When monthly recurring charges occur (e.g. Netflix, Spotify, AWS, iCloud), they will be automatically aggregated here with price hike tracking."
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
                {data.items.map(s => (
                  <tr key={s.id}>
                    <td>
                      <div style={{ fontWeight: 600, color: '#f8fafc' }}>{s.merchant}</div>
                      {s.price_hike_detected && (
                        <div style={{ fontSize: '0.72rem', color: '#fb7185', display: 'flex', alignItems: 'center', gap: '4px', marginTop: '2px' }}>
                          <AlertTriangle size={12} />
                          Price hiked from ₹{s.previous_amount}
                        </div>
                      )}
                    </td>
                    <td style={{ textTransform: 'capitalize', color: '#94a3b8' }}>
                      {s.frequency}
                    </td>
                    <td style={{ fontFamily: 'var(--font-mono)', color: '#cbd5e1' }}>
                      {s.last_charge_date}
                    </td>
                    <td style={{ fontFamily: 'var(--font-mono)', color: '#38bdf8' }}>
                      {s.next_expected_date}
                    </td>
                    <td>
                      <span className="badge" style={{ background: 'rgba(16,185,129,0.15)', color: '#34d399' }}>
                        Active
                      </span>
                    </td>
                    <td style={{ textAlign: 'right', fontWeight: 700, color: '#fff' }}>
                      ₹{s.amount.toLocaleString('en-IN', { minimumFractionDigits: 2 })}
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
