import React, { useState, useEffect } from 'react';
import { Search, Download, Filter, RefreshCw, Check, ArrowUpDown, Calendar, Receipt, UploadCloud } from 'lucide-react';
import SourceBadge from '../components/SourceBadge';
import EmptyState from '../components/EmptyState';
import { SkeletonTable } from '../components/Skeleton';
import StatementUploadModal from '../components/StatementUploadModal';
import { api } from '../api';

export default function Transactions({ onShowToast, refreshKey, onSyncGmail }) {
  const [transactions, setTransactions] = useState([]);
  const [categories, setCategories] = useState([]);
  const [loading, setLoading] = useState(true);

  // Filter states
  const [searchQuery, setSearchQuery] = useState('');
  const [typeFilter, setTypeFilter] = useState('All');
  const [categoryFilter, setCategoryFilter] = useState('All');
  const [sourceFilter, setSourceFilter] = useState('All');
  const [timeRange, setTimeRange] = useState('all');
  const [periodSummary, setPeriodSummary] = useState(null);
  const [updatingId, setUpdatingId] = useState(null);
  const [showImportModal, setShowImportModal] = useState(false);

  const handleImportSuccess = (res) => {
    loadTransactions();
    onShowToast?.(res?.message || `Successfully imported ${res?.imported_count || 0} transactions`, 'success');
  };

  const loadTransactions = async (silent = false) => {
    try {
      if (!silent) setLoading(true);
      const data = await api.getTransactions({
        q: searchQuery,
        type: typeFilter,
        category: categoryFilter,
        source: sourceFilter,
        time_range: timeRange,
        limit: 1000,
      });
      setTransactions(data.items || []);
      setPeriodSummary(data.period_summary || null);
    } catch (err) {
      if (!silent) {
        const msg = String(err?.message || '');
        if (!msg.includes('expired') && !msg.includes('401') && !msg.includes('Invalid authentication token')) {
          onShowToast?.(`Error loading transactions: ${msg}`, 'error');
        }
      }
    } finally {
      if (!silent) setLoading(false);
    }
  };

  useEffect(() => {
    loadTransactions();
    // Auto-poll every 5 seconds to ensure live real-time updates when phone pays
    const interval = setInterval(() => {
      loadTransactions(true);
    }, 5000);
    return () => clearInterval(interval);
  }, [typeFilter, categoryFilter, sourceFilter, timeRange, refreshKey]);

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

  // CSV Export
  const handleExportCSV = () => {
    if (transactions.length === 0) {
      onShowToast?.('No transactions to export', 'error');
      return;
    }
    const headers = ['ID', 'Date', 'Merchant', 'Amount', 'Currency', 'Type', 'Category', 'Source', 'UPI_Ref', 'Account_Last4'];
    const rows = transactions.map(t => [
      t.id,
      t.date,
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

  return (
    <div className="page-container page-transition-wrapper">
      {/* Time Window Selector Pills & Stats Banner */}
      <div className="panel" style={{ padding: '14px 20px', marginBottom: '16px' }}>
        <div style={{ display: 'flex', justifyContent: 'space-between', alignItems: 'center', flexWrap: 'wrap', gap: '12px' }}>
          <div style={{ display: 'flex', alignItems: 'center', gap: '8px', flexWrap: 'wrap' }}>
            <span style={{ fontSize: '0.8rem', color: 'var(--text-secondary)', fontWeight: 600, display: 'flex', alignItems: 'center', gap: '5px', marginRight: '4px' }}>
              <Calendar size={14} /> Period:
            </span>
            {[
              { id: 'all', label: 'All Time' },
              { id: '1w', label: '1 Week' },
              { id: '1m', label: '1 Month' },
              { id: '3m', label: '3 Months' },
              { id: '6m', label: '6 Months' },
              { id: '1y', label: '1 Year' },
            ].map(pill => (
              <button
                key={pill.id}
                onClick={() => setTimeRange(pill.id)}
                style={{
                  padding: '5px 13px',
                  borderRadius: '20px',
                  border: '1px solid',
                  fontSize: '0.78rem',
                  fontWeight: 600,
                  cursor: 'pointer',
                  transition: 'all 0.2s ease',
                  borderColor: timeRange === pill.id ? 'var(--primary)' : 'var(--border-subtle)',
                  background: timeRange === pill.id ? 'var(--primary-bg)' : 'transparent',
                  color: timeRange === pill.id ? 'var(--primary-light)' : 'var(--text-secondary)',
                  boxShadow: timeRange === pill.id ? '0 0 10px var(--primary-glow)' : 'none',
                }}
              >
                {pill.label}
              </button>
            ))}
          </div>

          {/* Period Summary Stats */}
          {periodSummary && (
            <div style={{ display: 'flex', alignItems: 'center', gap: '14px', background: 'rgba(255,255,255,0.03)', padding: '5px 14px', borderRadius: '12px', border: '1px solid var(--border-subtle)' }}>
              <div>
                <span style={{ fontSize: '0.68rem', color: 'var(--text-muted)', textTransform: 'uppercase', letterSpacing: '0.5px' }}>Spent</span>
                <div style={{ fontSize: '0.88rem', fontWeight: 700, color: 'var(--rose-light)' }}>
                  ₹{(periodSummary.total_spent || 0).toLocaleString('en-IN', { minimumFractionDigits: 0, maximumFractionDigits: 0 })}
                </div>
              </div>
              <div style={{ width: '1px', height: '20px', background: 'var(--border-subtle)' }} />
              <div>
                <span style={{ fontSize: '0.68rem', color: 'var(--text-muted)', textTransform: 'uppercase', letterSpacing: '0.5px' }}>Inflow</span>
                <div style={{ fontSize: '0.88rem', fontWeight: 700, color: 'var(--emerald-light)' }}>
                  ₹{(periodSummary.total_inflow || 0).toLocaleString('en-IN', { minimumFractionDigits: 0, maximumFractionDigits: 0 })}
                </div>
              </div>
              <div style={{ width: '1px', height: '20px', background: 'var(--border-subtle)' }} />
              <div>
                <span style={{ fontSize: '0.68rem', color: 'var(--text-muted)', textTransform: 'uppercase', letterSpacing: '0.5px' }}>Net</span>
                <div style={{ fontSize: '0.88rem', fontWeight: 700, color: (periodSummary.net_balance >= 0 ? 'var(--emerald-light)' : 'var(--rose-light)') }}>
                  {(periodSummary.net_balance >= 0 ? '+' : '')}₹{(periodSummary.net_balance || 0).toLocaleString('en-IN', { minimumFractionDigits: 0, maximumFractionDigits: 0 })}
                </div>
              </div>
            </div>
          )}
        </div>
      </div>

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
            <option value="notification">📱 Mobile Push</option>
            <option value="email">✉️ Gmail Sync</option>
            <option value="both">⚡ Cross-Source Unified</option>
          </select>

          {/* Action: Import Statement */}
          <button className="btn btn-primary" onClick={() => setShowImportModal(true)}>
            <UploadCloud size={15} />
            Import Statement
          </button>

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
          <span>Showing <b>{transactions.length}</b> transactions across <b>{groupKeys.length}</b> date groups</span>
          <span>Click any category dropdown to re-categorize instantly</span>
        </div>
      </div>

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
              searchQuery || typeFilter !== 'All' || categoryFilter !== 'All' || sourceFilter !== 'All'
                ? 'Try clearing the search query or adjusting your filters.'
                : 'No transactions found. Sync Gmail or perform a UPI transaction on your phone.'
            }
            actionText={
              searchQuery || typeFilter !== 'All' || categoryFilter !== 'All' || sourceFilter !== 'All'
                ? 'Clear Filters'
                : 'Sync Gmail Statements'
            }
            onAction={() => {
              if (searchQuery || typeFilter !== 'All' || categoryFilter !== 'All' || sourceFilter !== 'All') {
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
                </tr>
              </thead>
              <tbody>
                {groupKeys.map((groupDate) => {
                  const txList = groupedTransactions[groupDate];
                  return (
                    <React.Fragment key={groupDate}>
                      {/* Date Header Separator Row */}
                      <tr className="date-group-header">
                        <td colSpan={8} style={{ padding: '8px 16px' }}>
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
                          </td>
                          <td>
                            <div style={{ fontWeight: 600, color: '#f8fafc' }}>{t.merchant}</div>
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

      {/* Bank Statement Upload Modal (Phase 4) */}
      <StatementUploadModal
        isOpen={showImportModal}
        onClose={() => setShowImportModal(false)}
        onImportSuccess={handleImportSuccess}
      />
    </div>
  );
}

