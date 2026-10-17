import React from 'react';
import { ArrowDownLeft, ArrowUpRight, Scale, PiggyBank } from 'lucide-react';

const inr = (n) =>
  `₹${Number(n || 0).toLocaleString('en-IN', { minimumFractionDigits: 2, maximumFractionDigits: 2 })}`;

function Stat({ icon: Icon, label, value, sub, color }) {
  return (
    <div style={{ flex: '1 1 170px', minWidth: 0 }}>
      <div style={{ display: 'flex', alignItems: 'center', gap: '6px', fontSize: '0.72rem', color: '#94a3b8', textTransform: 'uppercase', letterSpacing: '0.5px' }}>
        <Icon size={13} style={{ color }} /> {label}
      </div>
      <div style={{ fontSize: '1.35rem', fontWeight: 700, color, marginTop: '4px', fontFamily: 'var(--font-mono)' }}>{value}</div>
      {sub && <div style={{ fontSize: '0.72rem', color: '#64748b', marginTop: '2px' }}>{sub}</div>}
    </div>
  );
}

/**
 * Total credit, total debit and net for the rows matching the current filters
 * (typically one month). Totals come from the server and cover every match, not only the visible page.
 */
export default function PeriodSummary({ summary, label }) {
  if (!summary) return null;

  const net = summary.net || 0;
  const netColor = net >= 0 ? '#34d399' : '#fb7185';
  const count = (n) => `${n} transaction${n === 1 ? '' : 's'}`;

  return (
    <div className="panel" style={{ padding: '16px 22px', marginBottom: '20px' }}>
      <div style={{ fontSize: '0.8rem', color: '#cbd5e1', fontWeight: 600, marginBottom: '12px' }}>
        Summary · {label}
      </div>
      <div style={{ display: 'flex', flexWrap: 'wrap', gap: '20px 28px' }}>
        <Stat icon={ArrowDownLeft} label="Total credit" value={inr(summary.total_credit)} sub={count(summary.credit_count)} color="#34d399" />
        <Stat icon={ArrowUpRight} label="Total debit" value={inr(summary.total_debit)} sub={count(summary.debit_count)} color="#fb7185" />
        <Stat icon={Scale} label="Net" value={`${net >= 0 ? '+' : '-'}${inr(Math.abs(net))}`} sub="credit − debit" color={netColor} />
        {summary.total_invested > 0 && (
          <Stat icon={PiggyBank} label="Invested" value={inr(summary.total_invested)} sub={`${count(summary.invested_count)} · not in net`} color="#818cf8" />
        )}
      </div>
    </div>
  );
}
