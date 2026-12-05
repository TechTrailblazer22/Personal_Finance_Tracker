import React, { useState, useEffect } from 'react';
import { Search, Download, RefreshCw, Calendar, Receipt, UploadCloud, Ban, CreditCard, Trash2, X, WifiOff } from 'lucide-react';
import SourceBadge from '../components/SourceBadge';
import EmptyState from '../components/EmptyState';
import { SkeletonTable } from '../components/Skeleton';
import StatementUploadModal from '../components/StatementUploadModal';
import PeriodSummary from '../components/PeriodSummary';
import PhoneSyncBanner from '../components/PhoneSyncBanner';
import { usePhoneSync } from '../hooks/usePhoneSync';
import { phoneWindow } from '../utils/phoneSyncRequest';
import { createLatestGate } from '../utils/latestRequest';
import { inr } from '../utils/money';
import {
  DATE_MODES,
  DEFAULT_FILTERS,
  MONTH_NAMES,
  describeDate,
  describeFilters,
  filtersToParams,
  hasActiveFilters,
  validateFilters,
  yearOptions,
} from '../utils/searchFilters';
import { api } from '../api';
import '../dashboard.css';

const PAGE_SIZE = 100;

function Field({ id, label, error, wide, children }) {
  return (
    <div className={`sx-field${error ? ' invalid' : ''}${wide ? ' sx-wide' : ''}`}>
      <label htmlFor={id}>{label}</label>
      {children}
      {error && <span className="sx-error" id={`${id}-error`} role="alert">{error}</span>}
    </div>
  );
}

export default function Transactions({ onShowToast, refreshKey, onOpenPayee, onSynced }) {
  const [transactions, setTransactions] = useState([]);
  const [categories, setCategories] = useState([]);
  const [loading, setLoading] = useState(true);
  const [loadError, setLoadError] = useState('');

  // What the user is typing (draft) is only used for a search when "Search Transactions" is pressed (applied)
  const [draft, setDraft] = useState(DEFAULT_FILTERS);
  const [applied, setApplied] = useState(DEFAULT_FILTERS);
  const [searchNonce, setSearchNonce] = useState(0);
  // Merchant box under the summary. It filters the list as you type (after a short pause); Clear empties the screen.
  const [merchantText, setMerchantText] = useState('');
  const merchantTimer = React.useRef(null);
  // Set by Clear: the screen shows nothing until the next search. Nothing stored is touched.
  const [cleared, setCleared] = useState(false);
  const clearedRef = React.useRef(false);
  const seenNonce = React.useRef(0);
  const [errors, setErrors] = useState({});
  const [appliedLabel, setAppliedLabel] = useState('All time');

  const [periodSummary, setPeriodSummary] = useState(null);
  const [totalCount, setTotalCount] = useState(0);
  const [loadingMore, setLoadingMore] = useState(false);
  const years = React.useMemo(() => yearOptions(), []);
  // Only the newest request may update the screen (slow old responses must not overwrite newer ones)
  const requestGate = React.useRef(createLatestGate());
  const [updatingId, setUpdatingId] = useState(null);
  const [removingId, setRemovingId] = useState(null);
  const [showImportModal, setShowImportModal] = useState(false);

  // Pulling new transactions from the connected source happens by itself when a search runs
  // idle | syncing | done | unavailable | error
  const [sync, setSync] = useState({ status: 'idle', message: '', added: 0 });
  const syncInFlight = React.useRef(false);
  // startSync outlives the render that created it: always reload with the filters of the latest render
  const reloadLatest = React.useRef(() => {});
  const onSyncedLatest = React.useRef(onSynced);
  onSyncedLatest.current = onSynced;

  // The phone app can be asked to check its messages for the searched period; when it finishes, show what it found
  const phone = usePhoneSync({
    onFinished: (res) => {
      if (res.status === 'done' && Number(res.imported) > 0) {
        reloadLatest.current();
        onSyncedLatest.current?.();
        onShowToast?.(`📱 Your phone found ${res.imported} new transaction${res.imported === 1 ? '' : 's'}.`, 'success');
      }
    },
  });

  const startSync = async () => {
    if (syncInFlight.current) return; // searches in quick succession share one sync
    syncInFlight.current = true;
    setSync({ status: 'syncing', message: '', added: 0 });
    try {
      const res = await api.syncTransactions();
      const added = Number(res?.new_records_count) || 0;
      if (res?.status === 'unavailable') {
        setSync({ status: 'unavailable', message: res.message || '', added: 0 });
      } else if (added > 0) {
        setSync({ status: 'done', message: '', added });
        reloadLatest.current(); // show what was just found, with the filters as they are now
        onSyncedLatest.current?.();
      } else {
        setSync({ status: 'done', message: '', added: 0 });
      }
    } catch (err) {
      setSync({ status: 'error', message: String(err?.message || 'Could not check for new transactions.'), added: 0 });
    } finally {
      syncInFlight.current = false;
    }
  };

  // Once when the page opens, so the first list is current as well
  useEffect(() => {
    startSync();
  }, []);

  const handleImportSuccess = (res) => {
    loadTransactions();
    onShowToast?.(res?.message || `Successfully imported ${res?.imported_count || 0} transactions`, 'success');
  };

  const setField = (name, value) => {
    setDraft((prev) => ({ ...prev, [name]: value }));
    setErrors((prev) => (prev[name] ? { ...prev, [name]: undefined } : prev));
  };

  const chooseDateMode = (mode) => {
    setDraft((prev) => {
      const now = new Date();
      const next = { ...prev, dateMode: mode };
      if (mode === 'month' && !prev.month) {
        next.month = String(now.getMonth() + 1);
        next.year = String(now.getFullYear());
      }
      return next;
    });
    setErrors({});
  };

  const queryParams = (filters, extra = {}) => ({ ...filtersToParams(filters), limit: PAGE_SIZE, ...extra });

  const loadTransactions = async (silent = false) => {
    clearedRef.current = false;
    setCleared(false);
    const requestId = requestGate.current.begin();
    try {
      if (!silent) setLoading(true);
      setLoadError('');
      const data = await api.getTransactions(queryParams(applied));
      if (!requestGate.current.isLatest(requestId)) return; // a newer search/refresh superseded this response
      setTransactions(data.items || []);
      setPeriodSummary(data.period_summary || null);
      setTotalCount(data.total ?? (data.items || []).length);
      setAppliedLabel(describeDate(applied));
      if (data.categories?.length) setCategories(data.categories);
    } catch (err) {
      if (requestGate.current.isLatest(requestId)) {
        const msg = String(err?.message || '');
        if (!msg.includes('expired') && !msg.includes('401') && !msg.includes('Invalid authentication token')) {
          setLoadError(msg || 'The server could not be reached.');
        }
      }
    } finally {
      if (requestGate.current.isLatest(requestId)) setLoading(false);
    }
  };

  reloadLatest.current = () => {
    if (!clearedRef.current) loadTransactions(true);
  };

  // Appends the next page. Filters are the same as the first page, so rows never repeat or skip.
  const loadMore = async () => {
    if (loadingMore || transactions.length >= totalCount) return;
    const requestId = requestGate.current.begin();
    setLoadingMore(true);
    try {
      const data = await api.getTransactions(queryParams(applied, { offset: transactions.length }));
      if (!requestGate.current.isLatest(requestId)) return;
      setTransactions((prev) => [...prev, ...(data.items || [])]);
      setPeriodSummary(data.period_summary || null);
      setTotalCount(data.total ?? totalCount);
    } catch (err) {
      if (requestGate.current.isLatest(requestId)) onShowToast?.(`Error loading more: ${err.message}`, 'error');
    } finally {
      if (requestGate.current.isLatest(requestId)) setLoadingMore(false);
    }
  };

  // Live updates arrive through refreshKey, which App bumps when the transaction count changes.
  // A screen the user cleared stays cleared until they search again (a new searchNonce).
  useEffect(() => {
    if (clearedRef.current && seenNonce.current === searchNonce) return;
    seenNonce.current = searchNonce;
    loadTransactions();
  }, [searchNonce, refreshKey]);

  const runSearch = (event) => {
    event?.preventDefault();
    clearTimeout(merchantTimer.current);
    const candidate = { ...draft, merchant: merchantText };
    const found = validateFilters(candidate);
    setErrors(found);
    if (Object.keys(found).length > 0) return;
    setDraft(candidate);
    setApplied(candidate);
    setSearchNonce((n) => n + 1);
    startSync(); // the list shows saved results straight away; anything new is added when the sync finishes
    phone.ask(phoneWindow(candidate)); // and the phone is asked to check its messages for the same period
  };

  const clearFilters = () => {
    clearTimeout(merchantTimer.current);
    setMerchantText('');
    setDraft(DEFAULT_FILTERS);
    setApplied(DEFAULT_FILTERS);
    setErrors({});
    setSearchNonce((n) => n + 1);
  };

  // Typing in the merchant box narrows the list a moment after typing stops. No sync, nothing stored changes.
  const onMerchantChange = (text) => {
    setMerchantText(text);
    clearTimeout(merchantTimer.current);
    merchantTimer.current = setTimeout(() => {
      setDraft((d) => ({ ...d, merchant: text }));
      setApplied((a) => ({ ...a, merchant: text }));
      setSearchNonce((n) => n + 1);
    }, 350);
  };

  // Clear: empty what is shown (rows, totals, filters, merchant text). Display only: no stored transaction,
  // account or connection is touched, and nothing is fetched until the next search.
  const clearResults = () => {
    clearTimeout(merchantTimer.current);
    requestGate.current.begin(); // an answer still on its way must not refill the screen
    clearedRef.current = true;
    seenNonce.current = searchNonce;
    setCleared(true);
    setMerchantText('');
    setDraft(DEFAULT_FILTERS);
    setApplied(DEFAULT_FILTERS);
    setErrors({});
    setTransactions([]);
    setPeriodSummary(null);
    setTotalCount(0);
    setLoading(false);
    setLoadError('');
  };

  useEffect(() => () => clearTimeout(merchantTimer.current), []);

  const draftChanged = JSON.stringify(draft) !== JSON.stringify(applied);

  // Inline Category Update
  const handleCategoryChange = async (txnId, newCategory) => {
    try {
      setUpdatingId(txnId);
      await api.updateCategory(txnId, newCategory);
      setTransactions(prev =>
        prev.map(t => (t.id === txnId ? { ...t, category: newCategory } : t))
      );
      onShowToast?.(`Updated transaction category to "${newCategory}"`, 'success');
    } catch (err) {
      onShowToast?.(`Failed to update category: ${err.message}`, 'error');
    } finally {
      setUpdatingId(null);
    }
  };

  // Say whether a payment was made on a credit card (when the app could not tell). Home's numbers depend on it.
  const handleCardToggle = async (t) => {
    const next = !t.is_card;
    try {
      setUpdatingId(t.id);
      await api.setTransactionCard(t.id, next);
      setTransactions(prev => prev.map(x => (x.id === t.id ? { ...x, is_card: next } : x)));
      loadTransactions(true); // the totals and the "left out of Home" note depend on it
      onSynced?.(); // so does Home
      onShowToast?.(next ? `Marked "${t.merchant}" as a credit-card purchase.` : `Marked "${t.merchant}" as not a credit-card purchase.`, 'success');
    } catch (err) {
      onShowToast?.(`Could not update transaction: ${err.message}`, 'error');
    } finally {
      setUpdatingId(null);
    }
  };

  // Wrongly imported (ad, offer, notice): delete it and block that message shape for future imports
  const handleNotATransaction = async (t) => {
    if (!window.confirm(`Remove "${t.merchant}" (${inr(t.amount)}) as not a transaction?\nSimilar messages will be skipped in future imports.`)) return;
    try {
      setRemovingId(t.id);
      const res = await api.markNotTransaction(t.id);
      setTransactions(prev => prev.filter(x => x.id !== t.id));
      loadTransactions(true); // refresh the credit / debit / net totals
      onShowToast?.(res.template_blocked ? 'Removed. Look-alike messages will be skipped from now on.' : 'Removed.', 'success');
    } catch (err) {
      onShowToast?.(`Could not remove transaction: ${err.message}`, 'error');
    } finally {
      setRemovingId(null);
    }
  };

  const handleClearSmsImports = async () => {
    if (!window.confirm('Remove ALL transactions imported from SMS?\nUse this before re-importing with the improved filter. Gmail, mobile alerts, statements and manual entries are not touched.')) return;
    try {
      const res = await api.clearSmsImports();
      onShowToast?.(`Removed ${res.removed} SMS-imported transactions`, 'success');
      loadTransactions();
    } catch (err) {
      onShowToast?.(`Could not clear SMS imports: ${err.message}`, 'error');
    }
  };

  // CSV Export
  const handleExportCSV = () => {
    if (transactions.length === 0) {
      onShowToast?.('No transactions to export', 'error');
      return;
    }
    const headers = ['ID', 'Date', 'Time', 'Merchant', 'Amount', 'Currency', 'Type', 'Category', 'Source', 'UPI_Ref', 'Account_Last4'];
    const rows = transactions.map(t => [
      t.id,
      t.display_date,
      t.time || '',
      `"${(t.merchant || '').replace(/"/g, '""')}"`,
      t.amount,
      t.currency,
      t.type,
      `"${t.category}"`,
      `"${t.sources}"`,
      `"${t.upi_ref}"`,
      `"${t.account_last4}"`,
    ]);

    const csvContent = 'data:text/csv;charset=utf-8,' + [headers.join(','), ...rows.map(e => e.join(','))].join('\n');
    const encodedUri = encodeURI(csvContent);
    const link = document.createElement('a');
    link.setAttribute('href', encodedUri);
    link.setAttribute('download', `nexus_transactions_${new Date().toISOString().slice(0, 10)}.csv`);
    document.body.appendChild(link);
    link.click();
    document.body.removeChild(link);
    onShowToast?.(`Exported ${transactions.length} transactions to CSV`, 'success');
  };

  // Group transactions by Date Header (e.g., Today, Yesterday, or Display Date)
  const groupedTransactions = transactions.reduce((acc, tx) => {
    const groupKey = tx.display_date || tx.date || 'Earlier';
    if (!acc[groupKey]) {
      acc[groupKey] = [];
    }
    acc[groupKey].push(tx);
    return acc;
  }, {});

  const groupKeys = Object.keys(groupedTransactions);
  const filtersActive = hasActiveFilters(applied);
  const chips = describeFilters(applied);

  return (
    <div className="page-container page-transition-wrapper">
      {/* Search panel: nothing is applied until "Search Transactions" is pressed */}
      <form className="panel sx-panel" onSubmit={runSearch} aria-label="Search transactions" noValidate>
        <div className="sx-head">
          <span className="sx-title">Search transactions</span>
          <div style={{ display: 'flex', gap: 8, flexWrap: 'wrap' }}>
            <button type="button" className="btn btn-secondary" onClick={() => setShowImportModal(true)} title="Upload a bank statement file (CSV or PDF). Everything else is brought in automatically when you search.">
              <UploadCloud size={15} />
              Upload bank statement
            </button>
            <button type="button" className="btn btn-secondary" onClick={handleExportCSV}>
              <Download size={15} />
              Export CSV
            </button>
            <button type="button" className="btn btn-secondary btn-icon" onClick={() => loadTransactions()} title="Reload" aria-label="Reload">
              <RefreshCw size={15} className={loading ? 'spin-anim' : ''} />
            </button>
          </div>
        </div>

        <div className="sx-grid">
          <Field id="sx-date" label="Date">
            <select id="sx-date" className="form-select" value={draft.dateMode} onChange={(e) => chooseDateMode(e.target.value)}>
              {DATE_MODES.map((m) => <option key={m.value} value={m.value}>{m.label}</option>)}
            </select>
          </Field>

          {draft.dateMode === 'month' && (
            <>
              <Field id="sx-month" label="Month" error={errors.month}>
                <select id="sx-month" className="form-select" value={draft.month} onChange={(e) => setField('month', e.target.value)} aria-invalid={Boolean(errors.month)}>
                  <option value="">Choose…</option>
                  {MONTH_NAMES.map((name, i) => <option key={name} value={String(i + 1)}>{name}</option>)}
                </select>
              </Field>
              <Field id="sx-year" label="Year" error={errors.year}>
                <select id="sx-year" className="form-select" value={draft.year} onChange={(e) => setField('year', e.target.value)} aria-invalid={Boolean(errors.year)}>
                  <option value="">Choose…</option>
                  {years.map((y) => <option key={y} value={String(y)}>{y}</option>)}
                </select>
              </Field>
            </>
          )}

          {draft.dateMode === 'range' && (
            <>
              <Field id="sx-from" label="From" error={errors.from}>
                <input id="sx-from" type="date" className="form-input" value={draft.from} max={draft.to || undefined} onChange={(e) => setField('from', e.target.value)} aria-invalid={Boolean(errors.from)} />
              </Field>
              <Field id="sx-to" label="To" error={errors.to}>
                <input id="sx-to" type="date" className="form-input" value={draft.to} min={draft.from || undefined} onChange={(e) => setField('to', e.target.value)} aria-invalid={Boolean(errors.to)} />
              </Field>
            </>
          )}

          <Field id="sx-type" label="Type">
            <select id="sx-type" className="form-select" value={draft.type} onChange={(e) => setField('type', e.target.value)}>
              <option value="All">All types</option>
              <option value="debit">Debit</option>
              <option value="credit">Credit</option>
              <option value="bill">Bill</option>
              <option value="investment">Investment</option>
            </select>
          </Field>

          <Field id="sx-category" label="Category">
            <select id="sx-category" className="form-select" value={draft.category} onChange={(e) => setField('category', e.target.value)}>
              <option value="All">All categories</option>
              {categories.map((cat) => <option key={cat} value={cat}>{cat}</option>)}
            </select>
          </Field>

          <Field id="sx-min" label="Min amount (₹)" error={errors.minAmount}>
            <input id="sx-min" type="number" inputMode="decimal" min="0" step="any" className="form-input" placeholder="0" value={draft.minAmount} onChange={(e) => setField('minAmount', e.target.value)} aria-invalid={Boolean(errors.minAmount)} />
          </Field>

          <Field id="sx-max" label="Max amount (₹)" error={errors.maxAmount}>
            <input id="sx-max" type="number" inputMode="decimal" min="0" step="any" className="form-input" placeholder="No limit" value={draft.maxAmount} onChange={(e) => setField('maxAmount', e.target.value)} aria-invalid={Boolean(errors.maxAmount)} />
          </Field>

          <Field id="sx-account" label="Account (last 4 digits)" error={errors.account}>
            <input id="sx-account" type="text" inputMode="numeric" maxLength={8} className="form-input" placeholder="e.g. 1234" value={draft.account} onChange={(e) => setField('account', e.target.value)} aria-invalid={Boolean(errors.account)} />
          </Field>

          <Field id="sx-source" label="Source">
            <select id="sx-source" className="form-select" value={draft.source} onChange={(e) => setField('source', e.target.value)}>
              <option value="All">All sources</option>
              <option value="statement">📄 Bank statement</option>
              <option value="sms">💬 SMS import</option>
              <option value="notification">📱 Mobile push</option>
              <option value="email">✉️ Gmail sync</option>
              <option value="both">⚡ Cross-source unified</option>
            </select>
          </Field>
        </div>

        <div className="sx-actions">
          <button type="submit" className="btn btn-primary">
            <Search size={15} />
            Search Transactions
          </button>
          <button type="button" className="btn btn-secondary" onClick={clearFilters} disabled={!hasActiveFilters(draft) && !filtersActive}>
            <X size={15} />
            Clear filters
          </button>
          {draft.source === 'sms' && applied.source === 'sms' && (
            <button type="button" className="btn btn-secondary" onClick={handleClearSmsImports} title="Remove all SMS-imported rows">
              <Trash2 size={15} />
              Clear SMS imports
            </button>
          )}
          {draftChanged && <span className="sx-stale">Filters changed. Press Search Transactions to apply them.</span>}
        </div>

        <div className="dx-muted" style={{ fontSize: '0.72rem', marginTop: 12 }}>
          Last 1 / 2 Months run from the same day of the month back, through today (a rolling window). Specific Month is the whole calendar month.
          All filters apply together.
        </div>
      </form>

      {/* Background sync status: never blocks the list */}
      {sync.status === 'syncing' && (
        <div className="dx-notice" role="status" style={{ marginBottom: 12 }}>
          <RefreshCw size={15} className="spin-anim" style={{ flexShrink: 0, marginTop: 1 }} />
          <div>Checking for new transactions… saved ones are shown below.</div>
        </div>
      )}
      {sync.status === 'done' && sync.added > 0 && (
        <div className="dx-notice" role="status" style={{ marginBottom: 12 }}>
          <div>Found {sync.added} new transaction{sync.added === 1 ? '' : 's'}; the list and totals include them.</div>
        </div>
      )}
      {sync.status === 'unavailable' && sync.message && (
        <div className="dx-notice" role="status" style={{ marginBottom: 12 }}>
          <div>{sync.message}</div>
        </div>
      )}
      {sync.status === 'error' && (
        <div className="dx-notice warn" role="alert" style={{ marginBottom: 12 }}>
          <div>Couldn't check for new transactions ({sync.message}). Showing what is already saved.</div>
          <button type="button" className="btn btn-secondary" onClick={startSync}>Retry</button>
        </div>
      )}

      <PhoneSyncBanner request={phone.request} onRetry={phone.retry} />

      {/* What was searched, how many matched, and the totals for exactly those rows */}
      <div className="sx-results" aria-live="polite">
        <b style={{ color: '#fff' }}>
          {loading ? 'Searching…' : `${totalCount.toLocaleString('en-IN')} matching transaction${totalCount === 1 ? '' : 's'}`}
        </b>
        {chips.map((c) => <span key={c.key} className="sx-chip">{c.label}</span>)}
      </div>

      {!loadError && (
        <div style={{ opacity: loading ? 0.55 : 1, transition: 'opacity 0.15s' }}>
          <PeriodSummary
            summary={cleared ? { total_credit: 0, total_debit: 0, net: 0, credit_count: 0, debit_count: 0, total_invested: 0 } : periodSummary}
            label={cleared ? 'Cleared' : appliedLabel}
          />
        </div>
      )}

      {/* Merchant search, directly under the summary box. Clear only empties the screen. */}
      <div className="sx-merchant-row">
        <div className="search-input-box" style={{ flex: 1 }}>
          <Search size={16} className="search-icon-inside" />
          <input
            id="sx-merchant"
            type="text"
            className="form-input"
            style={{ width: '100%' }}
            placeholder="Search merchant, e.g. swig"
            aria-label="Merchant"
            value={merchantText}
            onChange={(e) => onMerchantChange(e.target.value)}
            autoComplete="off"
          />
        </div>
        <button type="button" className="btn btn-secondary" onClick={clearResults} title="Empty the list. Nothing is deleted.">
          Clear
        </button>
      </div>

      {/* Transactions Table */}
      <div className="panel" style={{ padding: 0, overflow: 'hidden' }}>
        {cleared ? (
          <EmptyState
            icon={Receipt}
            title="Results cleared"
            description="This only clears the screen: none of your transactions were deleted. Search again to bring them back."
            actionText="Search Transactions"
            onAction={() => {
              setDraft(DEFAULT_FILTERS);
              setApplied(DEFAULT_FILTERS);
              setSearchNonce((n) => n + 1);
              startSync();
            }}
          />
        ) : loading ? (
          <div style={{ padding: '16px 20px' }}>
            <SkeletonTable rows={8} columns={8} />
          </div>
        ) : loadError ? (
          <EmptyState
            icon={WifiOff}
            iconColor="var(--rose-light)"
            iconBg="var(--rose-bg)"
            title="Couldn't load transactions"
            description={`${loadError} If the server was asleep it can take up to a minute to wake up.`}
            actionText="Try again"
            onAction={() => loadTransactions()}
          />
        ) : transactions.length === 0 ? (
          <EmptyState
            icon={Receipt}
            title="No matching transactions"
            description={
              filtersActive
                ? 'Nothing matches all of these filters together. Try widening the dates, shortening the merchant text, or clearing filters.'
                : 'No transactions yet. Search again in a moment, upload a bank statement, or make a payment with the phone app installed.'
            }
            actionText={filtersActive ? 'Clear filters' : 'Upload bank statement'}
            onAction={() => {
              if (filtersActive) clearFilters();
              else setShowImportModal(true);
            }}
          />
        ) : (
          <div className="table-wrapper" style={{ border: 'none' }}>
            <table className="data-table">
              <thead>
                <tr>
                  <th>Date</th>
                  <th>Merchant / Payee</th>
                  <th>Type</th>
                  <th>Category (Editable)</th>
                  <th>Channel Source</th>
                  <th>UPI Ref</th>
                  <th>Account</th>
                  <th style={{ textAlign: 'right' }}>Amount</th>
                  <th style={{ textAlign: 'center' }}>Card?</th>
                  <th style={{ textAlign: 'center' }}>Wrong?</th>
                </tr>
              </thead>
              <tbody>
                {groupKeys.map((groupDate) => {
                  const txList = groupedTransactions[groupDate];
                  return (
                    <React.Fragment key={groupDate}>
                      {/* Date Header Separator Row */}
                      <tr className="date-group-header">
                        <td colSpan={10} style={{ padding: '8px 16px' }}>
                          <span className="date-group-pill">
                            <Calendar size={12} /> {groupDate}
                          </span>
                        </td>
                      </tr>

                      {/* Transaction Rows for this date */}
                      {txList.map(t => (
                        <tr key={t.id}>
                          <td style={{ color: '#94a3b8', fontFamily: 'var(--font-mono)', fontSize: '0.8rem', whiteSpace: 'nowrap' }}>
                            {t.display_date}
                            {t.time && (
                              <div style={{ color: '#cbd5e1', fontSize: '0.74rem', marginTop: '2px' }}>{t.time}</div>
                            )}
                          </td>
                          <td>
                            {onOpenPayee ? (
                              <button
                                type="button"
                                onClick={() => onOpenPayee(t.merchant)}
                                title={`See everything with ${t.merchant}`}
                                style={{ background: 'none', border: 'none', padding: 0, cursor: 'pointer', fontWeight: 600, color: '#f8fafc', textAlign: 'left', textDecoration: 'underline dotted', textUnderlineOffset: '3px' }}
                              >
                                {t.merchant}
                              </button>
                            ) : (
                              <div style={{ fontWeight: 600, color: '#f8fafc' }}>{t.merchant}</div>
                            )}
                            {t.confidence === 'low' && (
                              <span style={{ fontSize: '0.68rem', color: '#fbbf24' }}>AI Inferred</span>
                            )}
                          </td>
                          <td>
                            <span className={`badge badge-${t.type}`}>
                              {t.type.toUpperCase()}
                            </span>
                            {t.is_card && (
                              <span className="badge badge-card" title="Made on a credit card" style={{ marginLeft: '6px' }}>
                                CARD
                              </span>
                            )}
                          </td>
                          <td>
                            <select
                              className="category-select-inline"
                              value={t.category}
                              disabled={updatingId === t.id}
                              onChange={e => handleCategoryChange(t.id, e.target.value)}
                            >
                              {(categories.length > 0 ? categories : ['Food', 'Bills', 'Entertainment', 'Shopping', 'Other']).map(cat => (
                                <option key={cat} value={cat}>{cat}</option>
                              ))}
                            </select>
                          </td>
                          <td>
                            <SourceBadge badgeText={t.source_badge} />
                          </td>
                          <td style={{ fontFamily: 'var(--font-mono)', color: '#64748b', fontSize: '0.78rem' }}>
                            {t.upi_ref || '----'}
                          </td>
                          <td style={{ fontFamily: 'var(--font-mono)', color: '#64748b' }}>
                            •••• {t.account_last4}
                          </td>
                          <td style={{ textAlign: 'right', fontWeight: 700, fontSize: '0.92rem', color: t.type === 'credit' ? '#34d399' : '#fff' }}>
                            {t.type === 'credit' ? '+' : '-'}{inr(t.amount)}
                          </td>
                          <td style={{ textAlign: 'center' }}>
                            {(t.type === 'debit' || t.type === 'credit') && (
                              <button
                                className="btn btn-secondary btn-icon"
                                title={t.is_card ? 'Made on a credit card. Click if it was not' : 'Click if this was paid with a credit card'}
                                aria-pressed={Boolean(t.is_card)}
                                disabled={updatingId === t.id}
                                onClick={() => handleCardToggle(t)}
                                style={t.is_card ? { color: '#a5b4fc', borderColor: 'rgba(99, 102, 241, 0.5)' } : undefined}
                              >
                                <CreditCard size={14} />
                              </button>
                            )}
                          </td>
                          <td style={{ textAlign: 'center' }}>
                            <button
                              className="btn btn-secondary btn-icon"
                              title="Not a transaction: remove and skip look-alikes"
                              disabled={removingId === t.id}
                              onClick={() => handleNotATransaction(t)}
                            >
                              <Ban size={14} />
                            </button>
                          </td>
                        </tr>
                      ))}
                    </React.Fragment>
                  );
                })}
              </tbody>
            </table>
          </div>
        )}
      </div>

      {/* Every row is reachable: the list loads a page at a time */}
      {!loading && !cleared && transactions.length > 0 && (
        <div style={{ display: 'flex', justifyContent: 'center', alignItems: 'center', gap: '14px', padding: '16px', color: '#94a3b8', fontSize: '0.82rem' }}>
          <span>Showing <b>{transactions.length}</b> of <b>{totalCount}</b></span>
          {transactions.length < totalCount && (
            <button className="btn btn-secondary" onClick={loadMore} disabled={loadingMore}>
              {loadingMore ? 'Loading…' : `Load ${Math.min(PAGE_SIZE, totalCount - transactions.length)} more`}
            </button>
          )}
        </div>
      )}

      {/* Bank Statement Upload Modal (Phase 4) */}
      <StatementUploadModal
        isOpen={showImportModal}
        onClose={() => setShowImportModal(false)}
        onImportSuccess={handleImportSuccess}
      />
    </div>
  );
}

