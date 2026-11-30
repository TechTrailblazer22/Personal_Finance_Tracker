import React, { useEffect, useMemo, useRef, useState } from 'react';
import { Search, X, Users, Calendar, ChevronDown } from 'lucide-react';
import PeriodSummary from '../components/PeriodSummary';
import SourceBadge from '../components/SourceBadge';
import EmptyState from '../components/EmptyState';
import { api } from '../api';
import { useRefreshOn } from '../hooks/useRefreshOn';
import { createLatestGate } from '../utils/latestRequest';
import { describePeriod, periodToParams, rangeProblem } from '../utils/payeePeriod';

const PAGE = 100;

const inr = (n) => `₹${Number(n || 0).toLocaleString('en-IN', { minimumFractionDigits: 2, maximumFractionDigits: 2 })}`;

function monthOptions(count = 24) {
  const now = new Date();
  return Array.from({ length: count }, (_, i) => {
    const d = new Date(now.getFullYear(), now.getMonth() - i, 1);
    const value = `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}`;
    return { value, label: d.toLocaleString('en-IN', { month: 'long', year: 'numeric' }) };
  });
}

/**
 * Search a payee by name, pick it from the dropdown, and see every transaction with them,
 * with total credit, total debit and net, for all time, one month or a custom duration.
 */
export default function PayeeExplorer({ initialPayee, onShowToast, refreshKey }) {
  const [text, setText] = useState('');
  const [suggestions, setSuggestions] = useState([]);
  const [suggestionsTotal, setSuggestionsTotal] = useState(0);
  const [open, setOpen] = useState(false);
  const [highlight, setHighlight] = useState(-1);
  const [searching, setSearching] = useState(false);

  const [payee, setPayee] = useState(null); // selected payee name
  const [period, setPeriod] = useState({ mode: 'all', month: monthOptions(1)[0].value, from: '', to: '' });

  const [items, setItems] = useState([]);
  const [total, setTotal] = useState(0);
  const [summary, setSummary] = useState(null);
  const [loading, setLoading] = useState(false);
  const [loadingMore, setLoadingMore] = useState(false);
  const [error, setError] = useState(null);

  const months = useMemo(() => monthOptions(), []);
  const suggestGate = useRef(createLatestGate());
  const listGate = useRef(createLatestGate());
  const boxRef = useRef(null);
  const problem = period.mode === 'range' ? rangeProblem(period.from, period.to) : null;

  // ---- suggestions (debounced; only the newest answer is used) ----------------------------------
  useEffect(() => {
    if (!open) return undefined;
    const id = suggestGate.current.begin();
    setSearching(true);
    const timer = setTimeout(async () => {
      try {
        const data = await api.getPayees({ q: text.trim(), limit: 12 });
        if (!suggestGate.current.isLatest(id)) return;
        setSuggestions(data.items || []);
        setSuggestionsTotal(data.total || 0);
        setHighlight(-1);
      } catch (err) {
        if (suggestGate.current.isLatest(id)) setSuggestions([]);
        onShowToast?.(`Could not search payees: ${err.message}`, 'error');
      } finally {
        if (suggestGate.current.isLatest(id)) setSearching(false);
      }
    }, 250);
    return () => clearTimeout(timer);
  }, [text, open]);

  // close the dropdown when clicking elsewhere
  useEffect(() => {
    const onDown = (e) => {
      if (boxRef.current && !boxRef.current.contains(e.target)) setOpen(false);
    };
    document.addEventListener('mousedown', onDown);
    return () => document.removeEventListener('mousedown', onDown);
  }, []);

  // arriving from the Transactions page with a payee already chosen
  useEffect(() => {
    if (initialPayee) choose(initialPayee);
  }, [initialPayee]);

  // ---- transactions for the chosen payee + period ------------------------------------------------
  const params = (extra = {}) => ({ payee, ...periodToParams(period), ...extra });

  const load = async (silent = false) => {
    if (!payee || problem) return;
    const id = listGate.current.begin();
    if (silent !== true) setLoading(true);
    setError(null);
    try {
      const data = await api.getTransactions(params({ limit: PAGE }));
      if (!listGate.current.isLatest(id)) return;
      setItems(data.items || []);
      setTotal(data.total || 0);
      setSummary(data.period_summary || null);
    } catch (err) {
      if (!listGate.current.isLatest(id)) return;
      setError(err.message);
    } finally {
      if (listGate.current.isLatest(id)) setLoading(false);
    }
  };

  useEffect(() => {
    load();
  }, [payee, period.mode, period.month, period.from, period.to]);
  // New payments from the phone change the totals for the payee being viewed
  useRefreshOn(refreshKey, () => load(true));

  const loadMore = async () => {
    if (loadingMore || items.length >= total) return;
    const id = listGate.current.begin();
    setLoadingMore(true);
    try {
      const data = await api.getTransactions(params({ limit: PAGE, offset: items.length }));
      if (!listGate.current.isLatest(id)) return;
      setItems((prev) => [...prev, ...(data.items || [])]);
      setTotal(data.total || 0);
      setSummary(data.period_summary || null);
    } catch (err) {
      if (listGate.current.isLatest(id)) onShowToast?.(`Could not load more: ${err.message}`, 'error');
    } finally {
      if (listGate.current.isLatest(id)) setLoadingMore(false);
    }
  };

  // ---- interactions ----------------------------------------------------------------------------------
  function choose(name) {
    setPayee(name);
    setText('');
    setOpen(false);
    setHighlight(-1);
  }

  const clearPayee = () => {
    setPayee(null);
    setItems([]);
    setTotal(0);
    setSummary(null);
    setError(null);
  };

  const onKeyDown = (e) => {
    if (e.key === 'ArrowDown') {
      e.preventDefault();
      setOpen(true);
      setHighlight((h) => Math.min(h + 1, suggestions.length - 1));
    } else if (e.key === 'ArrowUp') {
      e.preventDefault();
      setHighlight((h) => Math.max(h - 1, 0));
    } else if (e.key === 'Enter') {
      if (open && suggestions[highlight]) {
        e.preventDefault();
        choose(suggestions[highlight].name);
      } else if (open && suggestions.length === 1) {
        e.preventDefault();
        choose(suggestions[0].name);
      }
    } else if (e.key === 'Escape') {
      setOpen(false);
    }
  };

  const periodLabel = describePeriod(period);
  const set = (patch) => setPeriod((p) => ({ ...p, ...patch }));

  const grouped = useMemo(() => {
    const byDay = [];
    for (const t of items) {
      const day = t.display_date || t.date;
      if (!byDay.length || byDay[byDay.length - 1].day !== day) byDay.push({ day, rows: [t] });
      else byDay[byDay.length - 1].rows.push(t);
    }
    return byDay;
  }, [items]);

  return (
    <div className="page-container page-transition-wrapper">
      {/* Search + period */}
      <div className="panel" style={{ padding: '18px 22px', marginBottom: '20px' }}>
        <div style={{ display: 'flex', flexWrap: 'wrap', gap: '14px', alignItems: 'flex-start' }}>
          {/* Payee combobox */}
          <div ref={boxRef} style={{ position: 'relative', flex: '1 1 320px', minWidth: 0 }}>
            <div className="search-input-box">
              <Search size={16} className="search-icon-inside" />
              <input
                type="text"
                role="combobox"
                aria-expanded={open}
                aria-controls="payee-listbox"
                aria-autocomplete="list"
                aria-activedescendant={highlight >= 0 ? `payee-option-${highlight}` : undefined}
                aria-label="Search payee"
                className="form-input"
                placeholder={payee ? 'Search another payee…' : 'Search a payee by name, e.g. Swiggy'}
                value={text}
                onChange={(e) => {
                  setText(e.target.value);
                  setOpen(true);
                }}
                onFocus={() => setOpen(true)}
                onKeyDown={onKeyDown}
              />
            </div>

            {open && (
              <ul
                id="payee-listbox"
                role="listbox"
                className="panel"
                style={{
                  position: 'absolute', zIndex: 30, left: 0, right: 0, top: 'calc(100% + 6px)', margin: 0, padding: '6px',
                  listStyle: 'none', maxHeight: '340px', overflowY: 'auto', boxShadow: '0 12px 32px rgba(0,0,0,0.45)',
                }}
              >
                {searching && suggestions.length === 0 && (
                  <li style={{ padding: '10px 12px', color: '#94a3b8', fontSize: '0.85rem' }}>Searching…</li>
                )}
                {!searching && suggestions.length === 0 && (
                  <li style={{ padding: '10px 12px', color: '#94a3b8', fontSize: '0.85rem' }}>
                    {text.trim() ? `No payee matches “${text.trim()}”.` : 'No payees yet.'}
                  </li>
                )}
                {suggestions.map((s, i) => (
                  <li
                    key={s.name}
                    id={`payee-option-${i}`}
                    role="option"
                    aria-selected={i === highlight}
                    onMouseDown={(e) => {
                      e.preventDefault();
                      choose(s.name);
                    }}
                    onMouseEnter={() => setHighlight(i)}
                    style={{
                      display: 'flex', justifyContent: 'space-between', gap: '12px', padding: '9px 12px', borderRadius: '8px',
                      cursor: 'pointer', background: i === highlight ? 'rgba(99,102,241,0.18)' : 'transparent',
                    }}
                  >
                    <span style={{ fontWeight: 600, color: '#f8fafc', overflow: 'hidden', textOverflow: 'ellipsis', whiteSpace: 'nowrap' }}>{s.name}</span>
                    <span style={{ color: '#94a3b8', fontSize: '0.78rem', whiteSpace: 'nowrap' }}>
                      {s.count} txn{s.count === 1 ? '' : 's'}
                      {s.total_debit > 0 ? ` · paid ${inr(s.total_debit)}` : ''}
                      {s.total_credit > 0 ? ` · got ${inr(s.total_credit)}` : ''}
                    </span>
                  </li>
                ))}
                {suggestionsTotal > suggestions.length && (
                  <li style={{ padding: '8px 12px', color: '#64748b', fontSize: '0.76rem' }}>
                    Showing {suggestions.length} of {suggestionsTotal}. Keep typing to narrow it down.
                  </li>
                )}
              </ul>
            )}
          </div>

          {/* Period */}
          <div style={{ display: 'flex', flexWrap: 'wrap', gap: '10px', alignItems: 'center' }}>
            <div role="group" aria-label="Period" style={{ display: 'flex', gap: '6px' }}>
              {[
                ['all', 'All time'],
                ['month', 'Month'],
                ['range', 'Custom'],
              ].map(([mode, label]) => (
                <button
                  key={mode}
                  type="button"
                  className={`btn ${period.mode === mode ? 'btn-primary' : 'btn-secondary'}`}
                  aria-pressed={period.mode === mode}
                  onClick={() => set({ mode })}
                >
                  {mode === 'range' && <Calendar size={14} />} {label}
                </button>
              ))}
            </div>

            {period.mode === 'month' && (
              <select className="form-select" aria-label="Month" value={period.month} onChange={(e) => set({ month: e.target.value })}>
                {months.map((m) => (
                  <option key={m.value} value={m.value}>{m.label}</option>
                ))}
              </select>
            )}

            {period.mode === 'range' && (
              <>
                <label style={{ display: 'flex', alignItems: 'center', gap: '6px', color: '#94a3b8', fontSize: '0.8rem' }}>
                  From
                  <input type="date" className="form-input" aria-label="From date" value={period.from} max={period.to || undefined} onChange={(e) => set({ from: e.target.value })} />
                </label>
                <label style={{ display: 'flex', alignItems: 'center', gap: '6px', color: '#94a3b8', fontSize: '0.8rem' }}>
                  To
                  <input type="date" className="form-input" aria-label="To date" value={period.to} min={period.from || undefined} onChange={(e) => set({ to: e.target.value })} />
                </label>
              </>
            )}
          </div>
        </div>

        {problem && <div role="alert" style={{ marginTop: '10px', color: '#fb7185', fontSize: '0.82rem' }}>{problem}</div>}

        {payee && (
          <div style={{ marginTop: '14px', display: 'flex', alignItems: 'center', gap: '10px', flexWrap: 'wrap' }}>
            <span style={{ display: 'inline-flex', alignItems: 'center', gap: '8px', padding: '6px 6px 6px 14px', borderRadius: '20px', background: 'rgba(99,102,241,0.16)', border: '1px solid rgba(99,102,241,0.45)', color: '#e0e7ff', fontWeight: 600 }}>
              <Users size={14} /> {payee}
              <button type="button" className="btn btn-secondary btn-icon" aria-label={`Clear ${payee}`} onClick={clearPayee} style={{ padding: '2px' }}>
                <X size={14} />
              </button>
            </span>
          </div>
        )}
      </div>

      {/* Nothing chosen yet */}
      {!payee && (
        <div className="panel" style={{ padding: 0 }}>
          <EmptyState
            icon={Users}
            title="Find everything you paid or received from one payee"
            description="Start typing a name above and pick it from the list. You'll see every transaction with them and the total credit, debit and net."
          />
        </div>
      )}

      {/* Results */}
      {payee && !problem && (
        <>
          {summary && <PeriodSummary summary={summary} label={`${payee} · ${periodLabel}`} />}

          <div className="panel" style={{ padding: 0, overflow: 'hidden' }}>
            {loading && items.length === 0 ? (
              <div style={{ padding: '28px', color: '#94a3b8' }}>Loading transactions…</div>
            ) : error ? (
              <EmptyState icon={Users} title="Couldn't load these transactions" description={error} actionText="Try again" onAction={load} />
            ) : items.length === 0 ? (
              <EmptyState icon={Users} title={`No transactions with ${payee}`} description={`Nothing for ${periodLabel.toLowerCase()}. Try a different period.`} />
            ) : (
              <div className="table-wrapper" style={{ border: 'none' }}>
                <table className="data-table">
                  <thead>
                    <tr>
                      <th>Date</th>
                      <th>Type</th>
                      <th>Category</th>
                      <th>Channel</th>
                      <th>Reference</th>
                      <th style={{ textAlign: 'right' }}>Amount</th>
                    </tr>
                  </thead>
                  <tbody>
                    {grouped.map(({ day, rows }) => (
                      <React.Fragment key={day}>
                        <tr className="date-group-header">
                          <td colSpan={6} style={{ padding: '8px 16px' }}>
                            <span className="date-group-pill"><Calendar size={12} /> {day}</span>
                          </td>
                        </tr>
                        {rows.map((t) => (
                          <tr key={t.id}>
                            <td style={{ color: '#94a3b8', fontFamily: 'var(--font-mono)', fontSize: '0.8rem', whiteSpace: 'nowrap' }}>
                              {t.display_date}
                              {t.time && <div style={{ color: '#cbd5e1', fontSize: '0.74rem' }}>{t.time}</div>}
                            </td>
                            <td><span className={`badge badge-${t.type}`}>{t.type.toUpperCase()}</span></td>
                            <td>{t.category}</td>
                            <td><SourceBadge badgeText={t.source_badge} /></td>
                            <td style={{ fontFamily: 'var(--font-mono)', color: '#64748b', fontSize: '0.78rem' }}>{t.upi_ref || '----'}</td>
                            <td style={{ textAlign: 'right', fontWeight: 700, color: t.type === 'credit' ? '#34d399' : '#fff' }}>
                              {t.type === 'credit' ? '+' : '-'}{inr(t.amount)}
                            </td>
                          </tr>
                        ))}
                      </React.Fragment>
                    ))}
                  </tbody>
                </table>
              </div>
            )}

            {items.length > 0 && (
              <div style={{ display: 'flex', justifyContent: 'space-between', alignItems: 'center', padding: '12px 18px', borderTop: '1px solid var(--border-subtle)', fontSize: '0.8rem', color: '#94a3b8' }}>
                <span>Showing <b>{items.length}</b> of <b>{total}</b> transaction{total === 1 ? '' : 's'}</span>
                {items.length < total && (
                  <button type="button" className="btn btn-secondary" onClick={loadMore} disabled={loadingMore}>
                    <ChevronDown size={14} /> {loadingMore ? 'Loading…' : `Load ${Math.min(PAGE, total - items.length)} more`}
                  </button>
                )}
              </div>
            )}
          </div>
        </>
      )}
    </div>
  );
}
