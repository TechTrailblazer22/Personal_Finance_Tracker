import React, { useEffect, useState } from 'react';
import { CreditCard } from 'lucide-react';
import { api } from '../api';

/**
 * Choose when credit-card spending counts: when the card is used (default), or when its bill is paid from the bank.
 * [onChanged] runs after a successful change so the open pages can reload their numbers.
 */
export default function CardCountingSection({ onChanged }) {
  const [atPayment, setAtPayment] = useState(null); // null while loading
  const [busy, setBusy] = useState(false);
  const [message, setMessage] = useState(null); // { ok: boolean, text: string }

  useEffect(() => {
    let alive = true;
    api
      .getSettings()
      .then((s) => alive && setAtPayment(Boolean(s.count_cards_at_payment)))
      .catch((err) => alive && setMessage({ ok: false, text: `Could not load this setting: ${err.message}` }));
    return () => {
      alive = false;
    };
  }, []);

  const choose = async (next) => {
    if (busy || next === atPayment) return;
    try {
      setBusy(true);
      setMessage(null);
      const saved = await api.updateSettings({ count_cards_at_payment: next });
      setAtPayment(Boolean(saved.count_cards_at_payment));
      setMessage({ ok: true, text: 'Saved. Your totals now count credit cards this way.' });
      onChanged?.();
    } catch (err) {
      setMessage({ ok: false, text: err.message });
    } finally {
      setBusy(false);
    }
  };

  const option = (value, title, body) => (
    <label
      style={{ display: 'flex', gap: '10px', alignItems: 'flex-start', padding: '8px 0', cursor: busy || atPayment === null ? 'default' : 'pointer' }}
    >
      <input
        type="radio"
        name="card-counting"
        checked={atPayment === value}
        disabled={busy || atPayment === null}
        onChange={() => choose(value)}
        style={{ marginTop: '3px' }}
      />
      <span>
        <span style={{ display: 'block', color: '#e2e8f0', fontSize: '0.8rem', fontWeight: 600 }}>{title}</span>
        <span style={{ display: 'block', color: '#94a3b8', fontSize: '0.76rem', lineHeight: 1.5 }}>{body}</span>
      </span>
    </label>
  );

  return (
    <div className="profile-guarantee-box" style={{ marginBottom: '14px' }}>
      <div style={{ fontWeight: 600, color: '#e2e8f0', fontSize: '0.8rem', marginBottom: '4px', display: 'flex', alignItems: 'center', gap: '6px' }}>
        <CreditCard size={14} /> Credit card spending
      </div>
      <div style={{ color: '#94a3b8', fontSize: '0.78rem', lineHeight: 1.5, marginBottom: '6px' }}>
        Choose when a credit-card purchase counts as spending.
      </div>
      {option(
        false,
        'When I use the card',
        'A purchase counts on the day you make it. The payment of the card bill is not counted again.'
      )}
      {option(
        true,
        'When I pay the card bill',
        'Card purchases are left out (they stay in your list). The bank debit that pays the bill counts in the month it happens.'
      )}
      {message && (
        <div role="status" style={{ marginTop: '6px', fontSize: '0.78rem', color: message.ok ? '#34d399' : '#fb7185' }}>
          {message.text}
        </div>
      )}
    </div>
  );
}
