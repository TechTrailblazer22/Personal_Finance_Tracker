import React, { useState, useEffect } from 'react';
import { CalendarCheck, AlertCircle, CheckCircle2, RefreshCw, Clock, WifiOff } from 'lucide-react';
import EmptyState from '../components/EmptyState';
import { SkeletonTable } from '../components/Skeleton';
import { useCountUp } from '../hooks/useCountUp';
import { billState, dueLabel, summarizeBills } from '../utils/billStatus';
import { inr } from '../utils/money';
import { api } from '../api';
import { useRefreshOn } from '../hooks/useRefreshOn';
import '../dashboard.css';

const STATE_BADGE = {
  paid: { cls: 'badge-credit', text: 'PAID' },
  overdue: { cls: 'badge-debit', text: 'OVERDUE' },
  soon: { cls: 'badge-bill', text: 'DUE SOON' },
  pending: { cls: 'badge-bill', text: 'PENDING' },
};

export default function Bills({ onShowToast, refreshKey }) {
  const [items, setItems] = useState([]);
  const [loading, setLoading] = useState(true);
  const [loadError, setLoadError] = useState('');
  const [payingId, setPayingId] = useState(null);

  const summary = React.useMemo(() => summarizeBills(items), [items]);
  const animatedPendingAmount = useCountUp(summary.pendingAmount, 800, 2);

  const loadBills = async (silent = false) => {
    try {
      if (silent !== true) setLoading(true);
      setLoadError('');
      const res = await api.getBills();
      setItems(res.items || []);
    } catch (err) {
      // Keep any rows already shown, but say plainly that they could not be refreshed
      setLoadError(err?.message || 'The server could not be reached.');
    } finally {
      setLoading(false);
    }
  };

  useEffect(() => {
    loadBills();
  }, []);
  // The phone brought in a bill reminder (or one was paid elsewhere): show it without a loading flash
  useRefreshOn(refreshKey, () => loadBills(true));

  const handlePayBill = async (billId, billerName) => {
    try {
      setPayingId(billId);
      await api.payBill(billId);
      onShowToast?.(`Marked bill for ${billerName} as paid!`, 'success');
      loadBills();
    } catch (err) {
      onShowToast?.(`Failed to update bill: ${err.message}`, 'error');
    } finally {
      setPayingId(null);
    }
  };

  return (
    <div className="page-container page-transition-wrapper">
      {/* KPI Cards */}
      <div className="kpi-grid" style={{ marginBottom: '24px' }}>
        <div className="metric-card">
          <div className="metric-top">
            <span className="metric-label">Pending Bills Total</span>
            <div className="metric-icon-box" style={{ background: 'var(--amber-bg)', color: 'var(--amber-light)' }}>
              <Clock size={18} />
            </div>
          </div>
          <div className="metric-val" style={{ color: 'var(--amber-light)' }}>
            ₹{animatedPendingAmount.toLocaleString('en-IN', { minimumFractionDigits: 2, maximumFractionDigits: 2 })}
          </div>
          <div className="metric-subtitle">
            <span>{summary.pendingCount} bill{summary.pendingCount === 1 ? '' : 's'} awaiting payment</span>
          </div>
        </div>

        <div className="metric-card">
          <div className="metric-top">
            <span className="metric-label">Needs Attention</span>
            <div className="metric-icon-box" style={{ background: 'var(--rose-bg)', color: 'var(--rose-light)' }}>
              <AlertCircle size={18} />
            </div>
          </div>
          <div className="metric-val">{summary.overdueCount + summary.dueSoonCount}</div>
          <div className="metric-subtitle">
            <span>{summary.overdueCount} overdue · {summary.dueSoonCount} due within 7 days</span>
          </div>
        </div>
      </div>

      {/* Bills Ledger Panel */}
      <div className="panel">
        <div className="panel-header">
          <div>
            <span className="panel-title">📅 Utility & Credit Card Bills</span>
            <p style={{ fontSize: '0.76rem', color: '#64748b' }}>
              Due dates and amounts from your statement emails and statement / due-date SMS messages
            </p>
          </div>
          <button className="btn btn-secondary btn-icon" onClick={loadBills} title="Refresh" aria-label="Refresh bills">
            <RefreshCw size={15} className={loading ? 'spin-anim' : ''} />
          </button>
        </div>

        {loadError && items.length > 0 && (
          <div className="dx-notice warn" role="alert" style={{ marginBottom: 12 }}>
            <div>Couldn't refresh your bills just now, so this list may be out of date.</div>
            <button className="btn btn-secondary" onClick={loadBills}>Retry</button>
          </div>
        )}

        {loading && items.length === 0 ? (
          <div style={{ padding: '8px 12px' }}>
            <SkeletonTable rows={4} columns={7} />
          </div>
        ) : loadError && items.length === 0 ? (
          <EmptyState
            icon={WifiOff}
            iconColor="var(--rose-light)"
            iconBg="var(--rose-bg)"
            title="Couldn't load your bills"
            description={`${loadError} If the server was asleep it can take up to a minute to wake up.`}
            actionText="Try again"
            onAction={loadBills}
          />
        ) : items.length === 0 ? (
          <EmptyState
            icon={CalendarCheck}
            title="No bills found yet"
            description="Bills appear here when a card statement or due-date reminder arrives, from a statement email or an SMS from your bank. Search your transactions to check for new messages."
          />
        ) : (
          <div className="table-wrapper">
            <table className="data-table">
              <thead>
                <tr>
                  <th>Biller Name</th>
                  <th>Due Date</th>
                  <th>Minimum Due</th>
                  <th>Account</th>
                  <th>Status</th>
                  <th>Action</th>
                  <th style={{ textAlign: 'right' }}>Amount Due</th>
                </tr>
              </thead>
              <tbody>
                {items.map((b) => {
                  const state = billState(b);
                  const badge = STATE_BADGE[state];
                  return (
                    <tr key={b.id}>
                      <td style={{ fontWeight: 600, color: '#f8fafc' }}>{b.biller_name}</td>
                      <td style={{ fontFamily: 'var(--font-mono)', color: state === 'overdue' ? '#fb7185' : state === 'paid' ? '#94a3b8' : '#fbbf24' }}>
                        {b.due_date}
                        {state !== 'paid' && <div style={{ fontSize: '0.7rem', fontFamily: 'var(--font-sans)' }}>{dueLabel(b)}</div>}
                      </td>
                      <td style={{ color: '#94a3b8' }}>{b.minimum_due ? inr(b.minimum_due) : '----'}</td>
                      <td style={{ fontFamily: 'var(--font-mono)', color: '#64748b' }}>•••• {b.account_last4}</td>
                      <td>
                        <span className={`badge ${badge.cls}`}>{badge.text}</span>
                      </td>
                      <td>
                        {b.status !== 'paid' ? (
                          <button
                            className="btn btn-secondary"
                            style={{ padding: '4px 10px', fontSize: '0.74rem' }}
                            disabled={payingId === b.id}
                            onClick={() => handlePayBill(b.id, b.biller_name)}
                          >
                            {payingId === b.id ? 'Updating...' : 'Mark Paid'}
                          </button>
                        ) : (
                          <span style={{ fontSize: '0.74rem', color: '#34d399', display: 'flex', alignItems: 'center', gap: '4px' }}>
                            <CheckCircle2 size={13} /> Paid on {b.paid_date}
                          </span>
                        )}
                      </td>
                      <td style={{ textAlign: 'right', fontWeight: 700, color: '#fff' }}>{inr(b.amount_due)}</td>
                    </tr>
                  );
                })}
              </tbody>
            </table>
          </div>
        )}
      </div>
    </div>
  );
}
