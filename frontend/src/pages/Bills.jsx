import React, { useState, useEffect } from 'react';
import { CalendarCheck, AlertCircle, CheckCircle2, RefreshCw, Clock } from 'lucide-react';
import EmptyState from '../components/EmptyState';
import { SkeletonCard, SkeletonTable } from '../components/Skeleton';
import { useCountUp } from '../hooks/useCountUp';
import { api } from '../api';

export default function Bills({ onShowToast }) {
  const [billsData, setBillsData] = useState({ items: [], pending_count: 0, pending_amount: 0 });
  const [loading, setLoading] = useState(true);
  const [payingId, setPayingId] = useState(null);

  const animatedPendingAmount = useCountUp(billsData.pending_amount || 0, 800, 2);
  const animatedPendingCount = useCountUp(billsData.pending_count || 0, 600, 0);

  const loadBills = async () => {
    try {
      setLoading(true);
      const res = await api.getBills();
      setBillsData(res);
    } catch (err) {
      onShowToast?.(`Error loading bills: ${err.message}`, 'error');
    } finally {
      setLoading(false);
    }
  };

  useEffect(() => {
    loadBills();
  }, []);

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
            <span>{animatedPendingCount} bills awaiting payment</span>
          </div>
        </div>

        <div className="metric-card">
          <div className="metric-top">
            <span className="metric-label">Upcoming in Next 7 Days</span>
            <div className="metric-icon-box" style={{ background: 'var(--rose-bg)', color: 'var(--rose-light)' }}>
              <AlertCircle size={18} />
            </div>
          </div>
          <div className="metric-val">
            {billsData.items?.filter(b => b.status === 'pending').length || 0}
          </div>
          <div className="metric-subtitle">
            <span>Active reminders</span>
          </div>
        </div>
      </div>

      {/* Bills Ledger Panel */}
      <div className="panel">
        <div className="panel-header">
          <div>
            <span className="panel-title">📅 Utility & Credit Card Bills</span>
            <p style={{ fontSize: '0.76rem', color: '#64748b' }}>
              Tracks statement due dates, minimum dues, and payment completion
            </p>
          </div>
          <button className="btn btn-secondary btn-icon" onClick={loadBills} title="Refresh">
            <RefreshCw size={15} className={loading ? 'spin-anim' : ''} />
          </button>
        </div>

        {loading ? (
          <div style={{ padding: '8px 12px' }}>
            <SkeletonTable rows={4} columns={7} />
          </div>
        ) : billsData.items?.length === 0 ? (
          <EmptyState
            icon={CalendarCheck}
            title="No outstanding bills found"
            description="You're all caught up! When statement emails or utility alerts arrive, due dates and amounts will automatically register here."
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
                {billsData.items.map(b => (
                  <tr key={b.id}>
                    <td style={{ fontWeight: 600, color: '#f8fafc' }}>
                      {b.biller_name}
                    </td>
                    <td style={{ fontFamily: 'var(--font-mono)', color: b.status === 'pending' ? '#fbbf24' : '#94a3b8' }}>
                      {b.due_date}
                    </td>
                    <td style={{ color: '#94a3b8' }}>
                      {b.minimum_due ? `₹${b.minimum_due}` : '----'}
                    </td>
                    <td style={{ fontFamily: 'var(--font-mono)', color: '#64748b' }}>
                      •••• {b.account_last4}
                    </td>
                    <td>
                      <span className={`badge badge-${b.status === 'paid' ? 'credit' : 'bill'}`}>
                        {b.status.toUpperCase()}
                      </span>
                    </td>
                    <td>
                      {b.status === 'pending' ? (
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
                    <td style={{ textAlign: 'right', fontWeight: 700, color: '#fff' }}>
                      ₹{b.amount_due.toLocaleString('en-IN', { minimumFractionDigits: 2 })}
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
