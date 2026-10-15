import React, { useState } from 'react';
import { X, PlusCircle, CheckCircle } from 'lucide-react';
import { api } from '../api';

const VALID_CATEGORIES = [
  'Food & Dining', 'Shopping', 'Transportation', 'Entertainment',
  'Bills & Utilities', 'Healthcare', 'Travel', 'Education',
  'Income', 'Investment', 'Insurance', 'Groceries', 'Subscriptions',
  'Personal Care', 'Home', 'EMI & Loans', 'Tax', 'Other'
];

const today = () => new Date().toISOString().split('T')[0];

export default function AddTransactionModal({ onClose, onSuccess }) {
  const [form, setForm] = useState({
    date: today(),
    amount: '',
    merchant: '',
    type: 'debit',
    category: 'Other',
    account_last4: '',
    note: '',
  });
  const [isSubmitting, setIsSubmitting] = useState(false);
  const [error, setError] = useState(null);
  const [success, setSuccess] = useState(false);

  const set = (k) => (e) => setForm((f) => ({ ...f, [k]: e.target.value }));

  const handleSubmit = async (e) => {
    e.preventDefault();
    if (!form.amount || !form.merchant) {
      setError('Please fill in the amount and merchant name.');
      return;
    }
    try {
      setIsSubmitting(true);
      setError(null);
      await api.addManualTransaction({
        date: form.date,
        amount: parseFloat(form.amount),
        merchant: form.merchant.trim(),
        type: form.type,
        category: form.category,
        account_last4: form.account_last4.trim() || '----',
        note: form.note.trim() || null,
      });
      setSuccess(true);
      onSuccess?.();
      setTimeout(onClose, 1500);
    } catch (err) {
      setError(err.message || 'Failed to add transaction');
    } finally {
      setIsSubmitting(false);
    }
  };

  return (
    <div
      style={{
        position: 'fixed', inset: 0, zIndex: 1000,
        background: 'rgba(0,0,0,0.6)', backdropFilter: 'blur(6px)',
        display: 'flex', alignItems: 'center', justifyContent: 'center', padding: '20px',
      }}
      onClick={(e) => { if (e.target === e.currentTarget) onClose(); }}
    >
      <div
        style={{
          width: '100%', maxWidth: '480px',
          background: 'linear-gradient(135deg,rgba(15,23,42,0.98) 0%,rgba(30,41,59,0.98) 100%)',
          border: '1px solid rgba(99,102,241,0.3)',
          borderRadius: '16px', padding: '28px',
          boxShadow: '0 24px 64px rgba(0,0,0,0.6)',
        }}
      >
        {/* Header */}
        <div style={{ display: 'flex', alignItems: 'center', justifyContent: 'space-between', marginBottom: '24px' }}>
          <div style={{ display: 'flex', alignItems: 'center', gap: '10px' }}>
            <PlusCircle size={20} style={{ color: '#34d399' }} />
            <span style={{ fontSize: '1.05rem', fontWeight: 700, color: '#f1f5f9' }}>Add Transaction</span>
          </div>
          <button onClick={onClose} style={{ background: 'none', border: 'none', cursor: 'pointer', color: '#64748b', padding: '4px' }}>
            <X size={18} />
          </button>
        </div>

        {success ? (
          <div style={{ textAlign: 'center', padding: '20px 0', color: '#34d399' }}>
            <CheckCircle size={40} style={{ marginBottom: '10px' }} />
            <div style={{ fontWeight: 600, fontSize: '1rem' }}>Transaction added!</div>
          </div>
        ) : (
          <form onSubmit={handleSubmit} style={{ display: 'flex', flexDirection: 'column', gap: '14px' }}>

            {/* Type Toggle */}
            <div>
              <label style={labelStyle}>Type</label>
              <div style={{ display: 'flex', gap: '8px' }}>
                {['debit', 'credit'].map((t) => (
                  <button
                    key={t}
                    type="button"
                    onClick={() => setForm((f) => ({ ...f, type: t }))}
                    style={{
                      flex: 1, padding: '8px 0', borderRadius: '8px', border: '1px solid',
                      borderColor: form.type === t ? (t === 'debit' ? '#ef4444' : '#10b981') : 'rgba(255,255,255,0.1)',
                      background: form.type === t ? (t === 'debit' ? 'rgba(239,68,68,0.15)' : 'rgba(16,185,129,0.15)') : 'transparent',
                      color: form.type === t ? (t === 'debit' ? '#f87171' : '#34d399') : '#64748b',
                      cursor: 'pointer', fontWeight: 600, fontSize: '0.83rem', textTransform: 'capitalize',
                      transition: 'all 0.2s',
                    }}
                  >
                    {t === 'debit' ? '📤 Expense (Debit)' : '📥 Income (Credit)'}
                  </button>
                ))}
              </div>
            </div>

            {/* Amount & Date */}
            <div style={{ display: 'grid', gridTemplateColumns: '1fr 1fr', gap: '12px' }}>
              <div>
                <label style={labelStyle}>Amount (₹) *</label>
                <input
                  type="number" min="0.01" step="0.01"
                  placeholder="e.g. 250.00"
                  value={form.amount} onChange={set('amount')}
                  required style={inputStyle}
                />
              </div>
              <div>
                <label style={labelStyle}>Date *</label>
                <input
                  type="date" value={form.date} onChange={set('date')}
                  required style={inputStyle} max={today()}
                />
              </div>
            </div>

            {/* Merchant */}
            <div>
              <label style={labelStyle}>Merchant / Description *</label>
              <input
                type="text" placeholder="e.g. Swiggy, Petrol Pump, Salary"
                value={form.merchant} onChange={set('merchant')}
                required style={inputStyle}
              />
            </div>

            {/* Category */}
            <div>
              <label style={labelStyle}>Category</label>
              <select value={form.category} onChange={set('category')} style={inputStyle}>
                {VALID_CATEGORIES.map((c) => (
                  <option key={c} value={c}>{c}</option>
                ))}
              </select>
            </div>

            {/* Account Last4 & Note */}
            <div style={{ display: 'grid', gridTemplateColumns: '1fr 2fr', gap: '12px' }}>
              <div>
                <label style={labelStyle}>Card Last 4</label>
                <input
                  type="text" placeholder="1234" maxLength={4}
                  value={form.account_last4} onChange={set('account_last4')}
                  style={inputStyle}
                />
              </div>
              <div>
                <label style={labelStyle}>Note (optional)</label>
                <input
                  type="text" placeholder="Cash, ATM, reason..."
                  value={form.note} onChange={set('note')}
                  style={inputStyle}
                />
              </div>
            </div>

            {error && (
              <div style={{ padding: '10px 14px', background: 'rgba(239,68,68,0.1)', border: '1px solid rgba(239,68,68,0.3)', borderRadius: '8px', color: '#f87171', fontSize: '0.82rem' }}>
                {error}
              </div>
            )}

            <button
              type="submit"
              disabled={isSubmitting}
              className="btn btn-primary"
              style={{ width: '100%', justifyContent: 'center', marginTop: '4px' }}
            >
              {isSubmitting ? 'Adding...' : 'Add Transaction'}
            </button>
          </form>
        )}
      </div>
    </div>
  );
}

const labelStyle = {
  display: 'block', marginBottom: '5px',
  fontSize: '0.75rem', fontWeight: 600,
  color: '#64748b', textTransform: 'uppercase', letterSpacing: '0.04em',
};

const inputStyle = {
  width: '100%', padding: '9px 12px', borderRadius: '8px',
  border: '1px solid rgba(255,255,255,0.08)',
  background: 'rgba(15,23,42,0.6)',
  color: '#f1f5f9', fontSize: '0.87rem',
  outline: 'none', boxSizing: 'border-box',
};
