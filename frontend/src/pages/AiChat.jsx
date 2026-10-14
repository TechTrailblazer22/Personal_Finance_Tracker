import React, { useState, useRef, useEffect } from 'react';
import { Send, Bot, User, Sparkles, Database, Terminal } from 'lucide-react';
import { api } from '../api';

const SUGGESTIONS = [
  'How much did I spend on entertainment?',
  'Show all mobile push notifications',
  'Show all transactions above 500 rupees',
  'What was my total spend on BookMyShow?',
  'Show upcoming bills',
];

export default function AiChat({ onShowToast }) {
  const [messages, setMessages] = useState([
    {
      role: 'assistant',
      content: 'Hello! I am your read-only AI Financial Assistant. Ask me anything about your transactions, spending categories, bills, or mobile notifications.',
    },
  ]);
  const [input, setInput] = useState('');
  const [loading, setLoading] = useState(false);
  const messagesEndRef = useRef(null);

  const scrollToBottom = () => {
    messagesEndRef.current?.scrollIntoView({ behavior: 'smooth' });
  };

  useEffect(() => {
    scrollToBottom();
  }, [messages]);

  const handleSend = async (queryText) => {
    const q = (queryText || input).trim();
    if (!q || loading) return;

    setInput('');
    setMessages(prev => [...prev, { role: 'user', content: q }]);
    setLoading(true);

    try {
      const res = await api.sendChatMessage(q);
      setMessages(prev => [
        ...prev,
        {
          role: 'assistant',
          content: res.answer,
          sql: res.sql,
          columns: res.columns,
          rows: res.rows,
        },
      ]);
    } catch (err) {
      setMessages(prev => [
        ...prev,
        {
          role: 'assistant',
          content: `Sorry, an error occurred while processing your query: ${err.message}`,
        },
      ]);
    } finally {
      setLoading(false);
    }
  };

  return (
    <div className="page-container">
      {/* Suggestions Chips Bar */}
      <div style={{ display: 'flex', gap: '8px', flexWrap: 'wrap', marginBottom: '16px' }}>
        <span style={{ fontSize: '0.76rem', color: '#94a3b8', display: 'flex', alignItems: 'center', gap: '4px', fontWeight: 600 }}>
          <Sparkles size={13} /> Suggested prompts:
        </span>
        {SUGGESTIONS.map(s => (
          <button
            key={s}
            className="tab-btn"
            style={{ fontSize: '0.75rem', padding: '4px 10px', background: 'rgba(255,255,255,0.05)', color: '#cbd5e1' }}
            onClick={() => handleSend(s)}
          >
            {s}
          </button>
        ))}
      </div>

      {/* Chat Window */}
      <div className="chat-window">
        {/* Messages list */}
        <div className="chat-messages">
          {messages.map((m, idx) => (
            <div key={idx} className={`chat-bubble ${m.role}`}>
              <div style={{ display: 'flex', alignItems: 'center', gap: '8px', marginBottom: '6px', fontSize: '0.75rem', fontWeight: 700, opacity: 0.85 }}>
                {m.role === 'user' ? <User size={13} /> : <Bot size={13} />}
                {m.role === 'user' ? 'You' : 'Financial Assistant'}
              </div>

              <div>{m.content}</div>

              {/* Render SQL query if present */}
              {m.sql && (
                <div style={{ marginTop: '10px', background: 'rgba(0,0,0,0.4)', borderRadius: '6px', padding: '8px 12px', border: '1px solid rgba(255,255,255,0.08)' }}>
                  <div style={{ fontSize: '0.68rem', color: '#94a3b8', display: 'flex', alignItems: 'center', gap: '6px', marginBottom: '4px' }}>
                    <Terminal size={11} /> Read-Only SQLite Query
                  </div>
                  <code style={{ fontSize: '0.74rem', color: '#38bdf8', fontFamily: 'var(--font-mono)' }}>
                    {m.sql}
                  </code>
                </div>
              )}

              {/* Render Data Table if returned */}
              {m.rows && m.rows.length > 0 && (
                <div className="table-wrapper" style={{ marginTop: '12px', maxHeight: '240px', overflowY: 'auto' }}>
                  <table className="data-table" style={{ fontSize: '0.78rem' }}>
                    <thead>
                      <tr>
                        {m.columns?.map(col => (
                          <th key={col} style={{ padding: '8px 10px' }}>{col}</th>
                        ))}
                      </tr>
                    </thead>
                    <tbody>
                      {m.rows.map((row, rIdx) => (
                        <tr key={rIdx}>
                          {m.columns?.map(col => (
                            <td key={col} style={{ padding: '6px 10px' }}>
                              {typeof row[col] === 'number' && (col === 'amount' || col === 'amount_due' || col === 'total_amount')
                                ? `₹${Number(row[col]).toFixed(2)}`
                                : String(row[col] ?? '----')}
                            </td>
                          ))}
                        </tr>
                      ))}
                    </tbody>
                  </table>
                </div>
              )}
            </div>
          ))}

          {loading && (
            <div className="chat-bubble assistant" style={{ color: '#94a3b8' }}>
              <div style={{ display: 'flex', alignItems: 'center', gap: '6px' }}>
                <Bot size={14} className="spin-anim" /> Synthesizing SQL & analyzing records...
              </div>
            </div>
          )}

          <div ref={messagesEndRef} />
        </div>

        {/* Input area */}
        <form
          className="chat-input-area"
          onSubmit={e => {
            e.preventDefault();
            handleSend();
          }}
        >
          <input
            type="text"
            className="chat-input-field"
            placeholder="Ask a question about your personal finances..."
            value={input}
            onChange={e => setInput(e.target.value)}
            disabled={loading}
          />
          <button type="submit" className="btn btn-primary" disabled={loading || !input.trim()}>
            <Send size={16} />
            Ask
          </button>
        </form>
      </div>
    </div>
  );
}
