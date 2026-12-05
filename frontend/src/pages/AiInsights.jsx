import React, { useState, useEffect } from 'react';
import CardsCountedNote from '../components/CardsCountedNote';
import { Sparkles, AlertTriangle, CheckCircle2, RefreshCw, TrendingUp } from 'lucide-react';
import { api } from '../api';
import { useRefreshOn } from '../hooks/useRefreshOn';

export default function AiInsights({ onShowToast, refreshKey }) {
  const [data, setData] = useState({ anomalies: [], narrative: '' });
  const [loading, setLoading] = useState(true);

  const loadInsights = async (silent = false) => {
    try {
      if (silent !== true) setLoading(true);
      const res = await api.getInsights();
      setData(res);
    } catch (err) {
      onShowToast?.(`Error generating insights: ${err.message}`, 'error');
    } finally {
      setLoading(false);
    }
  };

  useEffect(() => {
    loadInsights();
  }, []);
  useRefreshOn(refreshKey, () => loadInsights(true));

  return (
    <div className="page-container">
      <CardsCountedNote mode={data?.cards_counted} />
      {/* Executive Narrative Brief Panel */}
      <div className="panel" style={{ background: 'linear-gradient(135deg, rgba(99,102,241,0.12) 0%, rgba(15,23,42,0.85) 100%)', borderColor: 'rgba(99,102,241,0.3)' }}>
        <div className="panel-header">
          <div style={{ display: 'flex', alignItems: 'center', gap: '10px' }}>
            <div style={{ width: '32px', height: '32px', borderRadius: '8px', background: 'rgba(99,102,241,0.2)', display: 'flex', alignItems: 'center', justifyContent: 'center', color: '#a5b4fc' }}>
              <Sparkles size={18} />
            </div>
            <div>
              <span className="panel-title">AI Weekly Financial Narrative Brief</span>
              <p style={{ fontSize: '0.74rem', color: '#94a3b8' }}>
                Automated synthesis powered by local Ollama LLM / Rule Engine
              </p>
            </div>
          </div>
          <button className="btn btn-secondary btn-icon" onClick={loadInsights} title="Refresh Insights">
            <RefreshCw size={15} className={loading ? 'spin-anim' : ''} />
          </button>
        </div>

        <div style={{ fontSize: '0.92rem', lineHeight: 1.7, color: '#f1f5f9', padding: '8px 4px' }}>
          {loading ? (
            <div style={{ color: '#94a3b8' }}>Analyzing 3-month spending trends and anomalies...</div>
          ) : (
            data.narrative || 'All spending patterns are within normal 3-month rolling averages.'
          )}
        </div>
      </div>

      {/* Category Spend Spikes & Anomaly Table */}
      <div className="panel">
        <div className="panel-header">
          <div>
            <span className="panel-title">⚠️ Category Spend vs 3-Month Average Analysis</span>
            <p style={{ fontSize: '0.76rem', color: '#64748b' }}>
              Categories exceeding +30% compared to historical baselines are flagged as anomalies
            </p>
          </div>
        </div>

        {loading ? (
          <div style={{ padding: '36px', textAlign: 'center', color: '#94a3b8' }}>
            <RefreshCw size={20} className="spin-anim" style={{ margin: '0 auto 10px auto' }} />
            <div>Comparing categories...</div>
          </div>
        ) : data.anomalies?.length === 0 ? (
          <div style={{ padding: '36px', textAlign: 'center', color: '#64748b' }}>
            No category spend anomalies detected.
          </div>
        ) : (
          <div className="table-wrapper">
            <table className="data-table">
              <thead>
                <tr>
                  <th>Category</th>
                  <th>Current Month Spend</th>
                  <th>3-Month Average</th>
                  <th>% Change vs Avg</th>
                  <th>Anomaly Flag</th>
                  <th>Status</th>
                </tr>
              </thead>
              <tbody>
                {data.anomalies.map(item => (
                  <tr key={item.category}>
                    <td style={{ fontWeight: 600, color: '#f8fafc' }}>
                      {item.category}
                    </td>
                    <td style={{ fontWeight: 700, color: '#fff' }}>
                      ₹{item.current_spend.toLocaleString('en-IN', { minimumFractionDigits: 2 })}
                    </td>
                    <td style={{ color: '#94a3b8' }}>
                      ₹{item.avg_3m_spend.toLocaleString('en-IN', { minimumFractionDigits: 2 })}
                    </td>
                    <td style={{ fontWeight: 700, color: item.pct_change > 0 ? (item.is_anomaly ? '#fb7185' : '#f59e0b') : '#34d399' }}>
                      {item.pct_change > 0 ? `+${item.pct_change}%` : `${item.pct_change}%`}
                    </td>
                    <td>
                      {item.is_anomaly ? (
                        <span className="badge" style={{ background: 'rgba(239,68,68,0.2)', color: '#f87171', border: '1px solid rgba(239,68,68,0.4)' }}>
                          <AlertTriangle size={12} /> SPIKE DETECTED
                        </span>
                      ) : (
                        <span className="badge" style={{ background: 'rgba(16,185,129,0.12)', color: '#34d399' }}>
                          <CheckCircle2 size={12} /> Normal Range
                        </span>
                      )}
                    </td>
                    <td style={{ color: '#cbd5e1', fontSize: '0.8rem' }}>
                      {item.status_flag}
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
