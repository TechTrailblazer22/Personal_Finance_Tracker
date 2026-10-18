import React, { useState } from 'react';
import { inr, inrCompact, inrSigned } from '../utils/money';

/**
 * Twelve months of credit vs debit. Months with no transactions are drawn as a flat line (not as zero
 * spending), and the tooltip says so. Hover, keyboard focus and tap all reveal the exact figures.
 */
export default function CashFlowChart({ data = [], currentKey }) {
  const [active, setActive] = useState(null);

  if (!data.length || !data.some((d) => d.has_data)) {
    return (
      <div className="dx-notice">
        Not enough history yet. Once a few months of transactions are imported, your income and spending trend appears here.
      </div>
    );
  }

  const max = Math.max(...data.map((d) => Math.max(d.credit, d.debit)), 1);
  const height = (value) => `${Math.max(value > 0 ? 2 : 0, (value / max) * 100)}%`;

  return (
    <div>
      <div className="dx-chart" role="group" aria-label="Monthly credit and debit for the last 12 months">
        <div className="dx-chart-axis" aria-hidden="true">
          <span>{inrCompact(max)}</span>
          <span>{inrCompact(max / 2)}</span>
          <span>₹0</span>
        </div>
        <div className="dx-chart-plot">
          {data.map((d, i) => (
            <button
              type="button"
              key={d.month_key}
              className={`dx-col${d.has_data ? '' : ' nodata'}${d.month_key === currentKey ? ' current' : ''}${active === i ? ' active' : ''}`}
              onMouseEnter={() => setActive(i)}
              onMouseLeave={() => setActive(null)}
              onFocus={() => setActive(i)}
              onBlur={() => setActive(null)}
              onClick={() => setActive(active === i ? null : i)}
              aria-label={
                d.has_data
                  ? `${d.label}: credit ${inr(d.credit)}, debit ${inr(d.debit)}, net ${inrSigned(d.net)}`
                  : `${d.label}: no transactions`
              }
            >
              {active === i && (
                <span className="dx-tip" role="status">
                  <b>{d.label}</b>
                  {d.has_data ? (
                    <>
                      <span className="dx-tip-row"><span className="dx-pos">Credit</span><span>{inr(d.credit)}</span></span>
                      <span className="dx-tip-row"><span className="dx-neg">Debit</span><span>{inr(d.debit)}</span></span>
                      <span className="dx-tip-row"><span>Net</span><span className={d.net >= 0 ? 'dx-pos' : 'dx-neg'}>{inrSigned(d.net)}</span></span>
                    </>
                  ) : (
                    <span className="dx-muted">No transactions</span>
                  )}
                </span>
              )}
              <span className="dx-col-bars">
                {d.has_data && (
                  <>
                    <span className="dx-bar credit" style={{ height: height(d.credit) }} />
                    <span className="dx-bar debit" style={{ height: height(d.debit) }} />
                  </>
                )}
              </span>
              <span className="dx-col-label">{d.label.split(' ')[0]}</span>
            </button>
          ))}
        </div>
        <div className="dx-chart-foot" />
      </div>
      <div className="dx-legend">
        <span><i style={{ background: 'var(--emerald)' }} />Credit (income)</span>
        <span><i style={{ background: 'var(--rose)' }} />Debit (spending)</span>
        <span><i style={{ background: 'rgba(255,255,255,0.25)' }} />No transactions that month</span>
      </div>
    </div>
  );
}
