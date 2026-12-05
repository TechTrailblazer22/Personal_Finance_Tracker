import React, { useState, useEffect, useCallback } from 'react';
import CardsCountedNote from '../components/CardsCountedNote';
import {
  CalendarRange, TrendingDown, TrendingUp, Wallet,
  BarChart2, ChevronRight, RefreshCw,
} from 'lucide-react';
import { api } from '../api';
import { useRefreshOn } from '../hooks/useRefreshOn';
import { useCountUp } from '../hooks/useCountUp';

const INR = (v) => {
  const n = Number(v || 0);
  return '\u20b9' + n.toLocaleString('en-IN', { minimumFractionDigits: 0, maximumFractionDigits: 0 });
};

const BarRow = ({ label, spend, income, maxVal }) => {
  const spendPct = maxVal > 0 ? Math.min((spend / maxVal) * 100, 100) : 0;
  const incomePct = maxVal > 0 ? Math.min((income / maxVal) * 100, 100) : 0;
  const net = income - spend;
  return (
    <div style={{ marginBottom: '14px' }}>
      <div style={{ display: 'flex', justifyContent: 'space-between', marginBottom: '4px', fontSize: '0.78rem' }}>
        <span style={{ fontWeight: 600, color: '#e2e8f0' }}>{label}</span>
        <span style={{ color: net >= 0 ? '#34d399' : '#f87171', fontWeight: 600 }}>
          {net >= 0 ? '+' : ''}{INR(net)} net
        </span>
      </div>
      <div style={{ display: 'flex', flexDirection: 'column', gap: '4px' }}>
        <div style={{ display: 'flex', alignItems: 'center', gap: '8px' }}>
          <span style={{ width: '52px', fontSize: '0.7rem', color: '#f87171', textAlign: 'right' }}>Spend</span>
          <div style={{ flex: 1, height: '8px', background: 'rgba(248,113,113,0.12)', borderRadius: '4px', overflow: 'hidden' }}>
            <div style={{ width: spendPct + '%', height: '100%', background: 'linear-gradient(90deg,#ef4444,#f87171)', borderRadius: '4px', transition: 'width 0.7s ease' }} />
          </div>
          <span style={{ width: '80px', fontSize: '0.7rem', color: '#f87171' }}>{INR(spend)}</span>
        </div>
        <div style={{ display: 'flex', alignItems: 'center', gap: '8px' }}>
          <span style={{ width: '52px', fontSize: '0.7rem', color: '#34d399', textAlign: 'right' }}>Income</span>
          <div style={{ flex: 1, height: '8px', background: 'rgba(52,211,153,0.12)', borderRadius: '4px', overflow: 'hidden' }}>
            <div style={{ width: incomePct + '%', height: '100%', background: 'linear-gradient(90deg,#10b981,#34d399)', borderRadius: '4px', transition: 'width 0.7s ease' }} />
          </div>
          <span style={{ width: '80px', fontSize: '0.7rem', color: '#34d399' }}>{INR(income)}</span>
        </div>
      </div>
    </div>
  );
};

const PeriodTable = ({ data, activeRow, onRowClick }) => {
  if (!data || data.length === 0) {
    return (
      <div style={{ color: '#64748b', textAlign: 'center', padding: '48px', background: 'rgba(15,23,42,0.4)', borderRadius: '12px', border: '1px solid rgba(255,255,255,0.05)' }}>
        <CalendarRange size={32} style={{ marginBottom: '12px', color: '#334155' }} />
        <p>No data for this period yet.</p>
        <p style={{ fontSize: '0.8rem', marginTop: '6px' }}>Load starter data or upload a bank statement to see your spending history.</p>
      </div>
    );
  }

  const maxSpend = Math.max(...data.map((d) => d.spend || 0), 1);
  const recent10 = [...data].reverse().slice(0, 12).reverse();

  return (
    <div>
      <div className="panel" style={{ padding: '20px', marginBottom: '16px' }}>
        <div style={{ fontSize: '0.74rem', fontWeight: 700, color: '#64748b', textTransform: 'uppercase', letterSpacing: '0.06em', marginBottom: '16px', display: 'flex', alignItems: 'center', gap: '6px' }}>
          <BarChart2 size={14} /> Spend vs Income
        </div>
        {recent10.map((row) => (
          <BarRow
            key={row.month_key || row.week_key || row.year}
            label={row.month_label || row.week_label || row.year}
            spend={row.spend}
            income={row.income}
            maxVal={maxSpend}
          />
        ))}
      </div>

      <div className="panel" style={{ padding: 0, overflow: 'hidden' }}>
        <table style={{ width: '100%', borderCollapse: 'collapse', fontSize: '0.82rem' }}>
          <thead>
            <tr style={{ borderBottom: '1px solid rgba(255,255,255,0.06)', background: 'rgba(30,41,59,0.6)' }}>
              <th style={{ padding: '10px 16px', textAlign: 'left', color: '#64748b', fontWeight: 600 }}>Period</th>
              <th style={{ padding: '10px 16px', textAlign: 'right', color: '#f87171', fontWeight: 600 }}>Spent</th>
              <th style={{ padding: '10px 16px', textAlign: 'right', color: '#34d399', fontWeight: 600 }}>Income</th>
              <th style={{ padding: '10px 16px', textAlign: 'right', color: '#94a3b8', fontWeight: 600 }}>Net</th>
              <th style={{ padding: '10px 16px', textAlign: 'right', color: '#64748b', fontWeight: 600 }}>Txns</th>
            </tr>
          </thead>
          <tbody>
            {[...data].reverse().map((row, i) => {
              const key = row.month_key || row.week_key || row.year;
              const net = row.net || 0;
              const isActive = activeRow === key;
              return (
                <tr
                  key={key}
                  onClick={() => onRowClick && onRowClick(row)}
                  style={{
                    borderBottom: '1px solid rgba(255,255,255,0.04)',
                    cursor: onRowClick ? 'pointer' : 'default',
                    background: isActive
                      ? 'rgba(99,102,241,0.12)'
                      : i % 2 === 0 ? 'transparent' : 'rgba(30,41,59,0.3)',
                    transition: 'background 0.15s',
                  }}
                >
                  <td style={{ padding: '10px 16px', color: '#e2e8f0', fontWeight: 600 }}>
                    {row.month_label || row.week_label || row.year}
                    <ChevronRight size={12} style={{ marginLeft: '6px', color: '#334155', verticalAlign: 'middle' }} />
                  </td>
                  <td style={{ padding: '10px 16px', textAlign: 'right', color: '#f87171' }}>{INR(row.spend)}</td>
                  <td style={{ padding: '10px 16px', textAlign: 'right', color: '#34d399' }}>{INR(row.income)}</td>
                  <td style={{ padding: '10px 16px', textAlign: 'right', color: net >= 0 ? '#34d399' : '#f87171', fontWeight: 600 }}>
                    {net >= 0 ? '+' : ''}{INR(Math.abs(net))}
                  </td>
                  <td style={{ padding: '10px 16px', textAlign: 'right', color: '#64748b' }}>{row.count || 0}</td>
                </tr>
              );
            })}
          </tbody>
        </table>
      </div>
    </div>
  );
};

export default function SpendingTimeline({ onNavigate, refreshKey }) {
  const [data, setData] = useState(null);
  const [isLoading, setIsLoading] = useState(true);
  const [activeTab, setActiveTab] = useState('monthly');
  const [activeRow, setActiveRow] = useState(null);
  const [error, setError] = useState(null);

  const loadData = useCallback(async (silent = false) => {
    try {
      if (silent !== true) setIsLoading(true);
      setError(null);
      const result = await api.getSpendingTimeline();
      setData(result);
    } catch (err) {
      setError(err.message || 'Failed to load spending timeline');
    } finally {
      setIsLoading(false);
    }
  }, []);

  useEffect(() => { loadData(); }, [loadData]);
  useRefreshOn(refreshKey, () => loadData(true));

  const summary = data?.summary || {};
  const animSpend = useCountUp(summary.all_time_spend || 0, 900, 0);
  const animIncome = useCountUp(summary.all_time_income || 0, 900, 0);
  const allTimeNet = summary.all_time_net || 0;

  const tabs = [
    { id: 'yearly', label: 'Yearly', emoji: '📅' },
    { id: 'monthly', label: 'Monthly', emoji: '🗓️' },
    { id: 'weekly', label: 'Weekly', emoji: '📆' },
  ];

  const tableData = {
    yearly: data?.yearly || [],
    monthly: data?.monthly || [],
    weekly: data?.weekly || [],
  };

  const handleRowClick = (row) => {
    if (activeTab === 'yearly') {
      setActiveTab('monthly');
      setActiveRow(null);
    } else {
      onNavigate?.('transactions');
    }
  };

  return (
    <div className="page-container page-transition-wrapper">
      <CardsCountedNote mode={data?.cards_counted} />

      {/* All-Time KPI Cards */}
      <div className="kpi-grid" style={{ marginBottom: '24px' }}>
        <div className="metric-card">
          <div className="metric-top">
            <span className="metric-label">All-Time Spend</span>
            <div className="metric-icon-box" style={{ background: 'rgba(239,68,68,0.15)', color: '#f87171' }}>
              <TrendingDown size={18} />
            </div>
          </div>
          <div className="metric-val">{'\u20b9'}{animSpend.toLocaleString('en-IN')}</div>
          <div className="metric-subtitle">{summary.total_months || 0} months of history</div>
        </div>

        <div className="metric-card">
          <div className="metric-top">
            <span className="metric-label">All-Time Income</span>
            <div className="metric-icon-box" style={{ background: 'rgba(52,211,153,0.15)', color: '#34d399' }}>
              <TrendingUp size={18} />
            </div>
          </div>
          <div className="metric-val" style={{ color: '#34d399' }}>{'\u20b9'}{animIncome.toLocaleString('en-IN')}</div>
          <div className="metric-subtitle">{summary.total_years || 0} year(s) tracked</div>
        </div>

        <div className="metric-card">
          <div className="metric-top">
            <span className="metric-label">Net Savings</span>
            <div className="metric-icon-box" style={{ background: allTimeNet >= 0 ? 'rgba(52,211,153,0.15)' : 'rgba(239,68,68,0.15)', color: allTimeNet >= 0 ? '#34d399' : '#f87171' }}>
              <Wallet size={18} />
            </div>
          </div>
          <div className="metric-val" style={{ color: allTimeNet >= 0 ? '#34d399' : '#f87171' }}>
            {allTimeNet >= 0 ? '+' : '-'}{'\u20b9'}{Math.abs(allTimeNet).toLocaleString('en-IN')}
          </div>
          <div className="metric-subtitle">{allTimeNet >= 0 ? 'Saved across all time' : 'Net deficit overall'}</div>
        </div>

        <div className="metric-card">
          <div className="metric-top">
            <span className="metric-label">Active Weeks</span>
            <div className="metric-icon-box" style={{ background: 'rgba(99,102,241,0.15)', color: '#818cf8' }}>
              <CalendarRange size={18} />
            </div>
          </div>
          <div className="metric-val" style={{ color: '#818cf8' }}>{summary.total_weeks || 0}</div>
          <div className="metric-subtitle">{summary.total_months || 0} months • {summary.total_years || 0} year(s)</div>
        </div>
      </div>

      {/* Tab Switcher */}
      <div style={{ display: 'flex', gap: '4px', padding: '6px', background: 'rgba(15,23,42,0.7)', borderRadius: '12px', border: '1px solid rgba(255,255,255,0.06)', marginBottom: '16px' }}>
        {tabs.map((tab) => (
          <button
            key={tab.id}
            onClick={() => { setActiveTab(tab.id); setActiveRow(null); }}
            style={{
              flex: 1, padding: '9px 12px', borderRadius: '8px', border: 'none', cursor: 'pointer',
              fontSize: '0.82rem', fontWeight: 600, transition: 'all 0.2s',
              background: activeTab === tab.id ? 'rgba(99,102,241,0.25)' : 'transparent',
              color: activeTab === tab.id ? '#a5b4fc' : '#64748b',
            }}
          >
            {tab.emoji} {tab.label}
          </button>
        ))}
      </div>

      {/* Content */}
      {isLoading ? (
        <div style={{ textAlign: 'center', padding: '60px', color: '#64748b' }}>
          <RefreshCw size={24} className="spin-anim" style={{ marginBottom: '12px', display: 'block', margin: '0 auto 12px' }} />
          <div>Loading spending history...</div>
        </div>
      ) : error ? (
        <div className="panel" style={{ padding: '32px', textAlign: 'center', color: '#f87171' }}>
          <p style={{ marginBottom: '12px' }}>&#9888; {error}</p>
          <button className="btn btn-secondary" onClick={loadData}>Retry</button>
        </div>
      ) : (
        <PeriodTable
          data={tableData[activeTab]}
          activeRow={activeRow}
          onRowClick={handleRowClick}
        />
      )}

      {/* Help Banner */}
      <div style={{ marginTop: '20px', padding: '14px 20px', background: 'rgba(15,23,42,0.5)', borderRadius: '10px', border: '1px solid rgba(255,255,255,0.06)', fontSize: '0.78rem', color: '#64748b', lineHeight: 1.6 }}>
        <strong style={{ color: '#94a3b8' }}>&#128161; How to import past transactions:</strong><br />
        1. <strong style={{ color: '#e2e8f0' }}>Bank Statement Upload</strong> — Go to Transactions &gt; Upload Statement (CSV/PDF from HDFC, SBI, ICICI, Axis).<br />
        2. <strong style={{ color: '#e2e8f0' }}>Add Manually</strong> — Use "Add Transaction" in the sidebar for cash or missed transactions.<br />
        3. <strong style={{ color: '#e2e8f0' }}>Android SMS Import</strong> — Install the Android app and sign in with this account: it reads your bank SMS alerts and sends them here.
      </div>
    </div>
  );
}
