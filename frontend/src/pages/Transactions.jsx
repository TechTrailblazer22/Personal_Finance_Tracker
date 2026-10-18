import React, { useState, useEffect } from 'react';
import { Search, Download, RefreshCw, Calendar, Receipt, UploadCloud, Ban, Trash2 } from 'lucide-react';
import SourceBadge from '../components/SourceBadge';
import EmptyState from '../components/EmptyState';
import { SkeletonTable } from '../components/Skeleton';
import StatementUploadModal from '../components/StatementUploadModal';
import PeriodSummary from '../components/PeriodSummary';
import { createLatestGate } from '../utils/latestRequest';
import { api } from '../api';

// Last 24 calendar months, newest first, as { value: 'YYYY-MM', label: 'September 2026' }
function recentMonthOptions(count = 24) {
  const now = new Date();
  return Array.from({ length: count }, (_, i) => {
    const d = new Date(now.getFullYear(), now.getMonth() - i, 1);
    const value = `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}`;
    return { value, label: d.toLocaleString('en-IN', { month: 'long', year: 'numeric' }) };
  });
}

const PAGE_SIZE = 100;

export default function Transactions({ onShowToast, refreshKey, onSyncGmail, onOpenPayee }) {
  const [transactions, setTransactions] = useState([]);
  const [categories, setCategories] = useState([]);
  const [loading, setLoading] = useState(true);

  // Filter states
  const [searchQuery, setSearchQuery] = useState('');
  const [typeFilter, setTypeFilter] = useState('All');
  const [categoryFilter, setCategoryFilter] = useState('All');
  const [sourceFilter, setSourceFilter] = useState('All');
  const [monthFilter, setMonthFilter] = useState('All');
  const [periodSummary, setPeriodSummary] = useState(null);
  const [totalCount, setTotalCount] = useState(0);
  const [loadingMore, setLoadingMore] = useState(false);
  const monthOptions = React.useMemo(() => recentMonthOptions(), []);
  // Only the newest request may update the screen (slow old responses must not overwrite newer ones)
  const requestGate = React.useRef(createLatestGate());
  const [updatingId, setUpdatingId] = useState(null);
  const [removingId, setRemovingId] = useState(null);
  const [showImportModal, setShowImportModal] = useState(false);

  const handleImportSuccess = (res) => {
    loadTransactions();
    onShowToast?.(res?.message || `Successfully imported ${res?.imported_count || 0} transactions`, 'success');
  };

  const loadTransactions = async (silent = false) => {
    const requestId = requestGate.current.begin();
    try {
      if (!silent) setLoading(true);
      const data = await api.getTransactions({
        q: searchQuery,
        type: typeFilter,
        category: categoryFilter,
        source: sourceFilter,
        month: monthFilter,
        limit: PAGE_SIZE,
      });
      if (!requestGate.current.isLatest(requestId)) return; // a newer filter/refresh superseded this response
      setTransactions(data.items || []);
      setPeriodSummary(data.period_summary || null);
      setTotalCount(data.total ?? (data.items || []).length);
      if (data.categories?.length) setCategories(data.categories);
    } catch (err) {
      if (!silent && requestGate.current.isLatest(requestId)) {
        const msg = String(err?.message || '');
        if (!msg.includes('expired') && !msg.includes('401') && !msg.includes('Invalid authentication token')) {
          onShowToast?.(`Error loading transactions: ${msg}`, 'error');
        }
      }
    } finally {
      if (requestGate.current.isLatest(requestId)) setLoading(false);
    }
  };

  // Appends the next page. Filters are the same as the first page, so rows never repeat or skip.
  const loadMore = async () => {
    if (loadingMore || transactions.length >= totalCount) return;
    const requestId = requestGate.current.begin();
    setLoadingMore(true);
    try {
      const data = await api.getTransactions({
        q: searchQuery,
        type: typeFilter,
        category: categoryFilter,
        source: sourceFilter,
        month: monthFilter,
        limit: PAGE_SIZE,
        offset: transactions.length,
      });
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

  useEffect(() => {
    // Live updates arrive through refreshKey, which App bumps when the transaction count changes
    loadTransactions();
  }, [typeFilter, categoryFilter, sourceFilter, monthFilter, refreshKey]);

  // Debounced search
  useEffect(() => {
    const handler = setTimeout(() => {
      loadTransactions();
    }, 300);
    return () => clearTimeout(handler);
  }, [searchQuery]);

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

  // Wrongly imported (ad, offer, notice): delete it and block that message shape for future imports
  const handleNotATransaction = async (t) => {
    if (!window.confirm(`Remove "${t.merchant}" (₹${Number(t.amount).toFixed(2)}) as not a transaction?\nSimilar messages will be skipped in future imports.`)) return;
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
  const hasActiveFilters = Boolean(searchQuery) || typeFilter !== 'All' || categoryFilter !== 'All' || sourceFilter !== 'All' || monthFilter !== 'All';

  return (
    <div className="page-container page-transition-wrapper">
      {/* Filters Bar */}
      <div className="panel" style={{ padding: '18px 22px', marginBottom: '20px' }}>
        <div className="filter-bar">
          {/* Search Input */}
          <div className="search-input-box">
            <Search size={16} className="search-icon-inside" />
            <input
              type="text"
              className="form-input"
              placeholder="Search merchant, category, UPI ref..."
              value={searchQuery}
              onChange={e => setSearchQuery(e.target.value)}
            />
          </div>

          {/* Filter: Month (drives the credit / debit / net summary) */}
          <select
            className="form-select"
            value={monthFilter}
            onChange={e => setMonthFilter(e.target.value)}
            title="Show one month, with its total credit, debit and net"
          >
            <option value="All">All Time</option>
            {monthOptions.map(m => (
              <option key={m.value} value={m.value}>{m.label}</option>
            ))}
          </select>

          {/* Filter: Type */}
          <select
            className="form-select"
            value={typeFilter}
            onChange={e => setTypeFilter(e.target.value)}
          >
            <option value="All">All Types</option>
            <option value="debit">Debit</option>
            <option value="credit">Credit</option>
            <option value="bill">Bill</option>
            <option value="investment">Investment</option>
          </select>

          {/* Filter: Category */}
          <select
            className="form-select"
            value={categoryFilter}
            onChange={e => setCategoryFilter(e.target.value)}
          >
            <option value="All">All Categories</option>
            {categories.map(cat => (
              <option key={cat} value={cat}>{cat}</option>
            ))}
          </select>

          {/* Filter: Source Channel */}
          <select
            className="form-select"
            value={sourceFilter}
            onChange={e => setSourceFilter(e.target.value)}
          >
            <option value="All">All Ingestion Channels</option>
            <option value="statement">📄 Bank Statement</option>
            <option value="sms">💬 SMS Import</option>
            <option value="notification">📱 Mobile Push</option>
            <option value="email">✉️ Gmail Sync</option>
            <option value="both">⚡ Cross-Source Unified</option>
          </select>

          {/* Action: Import Statement */}
          <button className="btn btn-primary" onClick={() => setShowImportModal(true)}>
            <UploadCloud size={15} />
            Import Statement
          </button>

          {/* Action: Clear SMS imports (only when viewing the SMS channel) */}
          {sourceFilter === 'sms' && (
            <button className="btn btn-secondary" onClick={handleClearSmsImports} title="Remove all SMS-imported rows">
              <Trash2 size={15} />
              Clear SMS imports
            </button>
          )}

          {/* Action: Export CSV */}
          <button className="btn btn-secondary" onClick={handleExportCSV}>
            <Download size={15} />
            Export CSV
          </button>

          {/* Refresh */}
          <button className="btn btn-secondary btn-icon" onClick={() => loadTransactions()} title="Reload">
            <RefreshCw size={15} className={loading ? 'spin-anim' : ''} />
          </button>
        </div>

        {/* Results summary bar */}
        <div style={{ display: 'flex', justifyContent: 'space-between', alignItems: 'center', fontSize: '0.78rem', color: '#94a3b8', marginTop: '6px' }}>
          <span>
            Showing <b>{transactions.length}</b>{totalCount > transactions.length ? <> of <b>{totalCount}</b></> : null} transactions across <b>{groupKeys.length}</b> date groups
          </span>
          <span>Click any category dropdown to re-categorize instantly</span>
        </div>
      </div>

      {/* Total credit / debit / net for the selected period and filters */}
      <PeriodSummary
        summary={periodSummary}
        label={monthFilter === 'All' ? 'All time' : (monthOptions.find(m => m.value === monthFilter)?.label || monthFilter)}
      />

      {/* Transactions Table */}
      <div className="panel" style={{ padding: 0, overflow: 'hidden' }}>
        {loading ? (
          <div style={{ padding: '16px 20px' }}>
            <SkeletonTable rows={8} columns={8} />
          </div>
        ) : transactions.length === 0 ? (
          <EmptyState
            icon={Receipt}
            title="No matching transactions"
            description={
              hasActiveFilters
                ? 'Try clearing the search query or adjusting your filters.'
                : 'No transactions found. Sync Gmail or perform a UPI transaction on your phone.'
            }
            actionText={
              hasActiveFilters
                ? 'Clear Filters'
                : 'Sync Gmail Statements'
            }
            onAction={() => {
              if (hasActiveFilters) {
                setMonthFilter('All');
                setSearchQuery('');
                setTypeFilter('All');
                setCategoryFilter('All');
                setSourceFilter('All');
              } else if (onSyncGmail) {
                onSyncGmail();
              }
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
                        <td colSpan={9} style={{ padding: '8px 16px' }}>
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
                            {t.type === 'credit' ? '+' : '-'}₹{Number(t.amount).toFixed(2)}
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
      {!loading && transactions.length > 0 && (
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

