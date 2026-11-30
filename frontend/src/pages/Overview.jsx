import React, { useEffect, useState } from 'react';
import {
  ArrowDownLeft,
  ArrowUpRight,
  Scale,
  PiggyBank,
  Landmark,
  Rocket,
  Repeat,
  AlertTriangle,
  CalendarClock,
  Receipt,
  RefreshCw,
  WifiOff,
  TrendingUp,
  TrendingDown,
  Minus,
} from 'lucide-react';
import CashFlowChart from '../components/CashFlowChart';
import EmptyState from '../components/EmptyState';
import { Skeleton, SkeletonCard } from '../components/Skeleton';
import { inr, inrSigned, percentChange } from '../utils/money';
import '../dashboard.css';

const CATEGORY_COLORS = ['#6366f1', '#38bdf8', '#10b981', '#f59e0b', '#f43f5e', '#8b5cf6', '#64748b'];
const INVEST_COLORS = { sip: '#6366f1', ipo: '#38bdf8', other: '#64748b' };

const dayLabel = (iso) =>
  new Date(`${iso}T00:00:00`).toLocaleDateString('en-IN', { day: 'numeric', month: 'short' });

/** One credit / debit / net figure. */
function Kpi({ icon: Icon, label, value, sub, color, children }) {
  return (
    <div className="dx-kpi">
      <div className="dx-kpi-label"><Icon size={13} style={{ color }} />{label}</div>
      <div className="dx-kpi-value" style={{ color }}>{value}</div>
      {sub && <div className="dx-kpi-sub">{sub}</div>}
      {children}
    </div>
  );
}

/** "+11.1% vs the same days last month". Rising spending is bad news, rising income is good. */
function Delta({ pct, higherIsBetter, basis }) {
  if (pct === null || pct === undefined) {
    return <div className="dx-kpi-sub">No comparison yet</div>;
  }
  const flat = Math.abs(pct) < 0.05;
  const good = higherIsBetter ? pct > 0 : pct < 0;
  const Icon = flat ? Minus : pct > 0 ? TrendingUp : TrendingDown;
  return (
    <div className={`dx-delta ${flat ? 'flat' : good ? 'good' : 'bad'}`} title={`Compared with the ${basis}`}>
      <Icon size={12} />
      {percentChange(pct)} <span style={{ fontWeight: 500 }}>vs last month</span>
    </div>
  );
}

function PeriodCard({ title, note, period, deltas, showSavings }) {
  const net = period.net;
  const rate = period.savings_rate;
  const rateColor = rate === null || rate === undefined ? 'var(--text-muted)' : rate >= 20 ? 'var(--emerald)' : rate >= 0 ? 'var(--amber)' : 'var(--rose)';
  return (
    <section className="panel" aria-label={title}>
      <div className="dx-card-head">
        <span className="dx-card-title">{title}</span>
        <span className="dx-card-note">{note}</span>
      </div>
      <div className="dx-kpis">
        <Kpi icon={ArrowDownLeft} label="Total credit" value={inr(period.credit)} color="var(--emerald-light)"
          sub={`${period.credit_count} transaction${period.credit_count === 1 ? '' : 's'}`}>
          {deltas && <Delta pct={deltas.credit_pct} higherIsBetter basis={deltas.basis} />}
        </Kpi>
        <Kpi icon={ArrowUpRight} label="Total debit" value={inr(period.debit)} color="var(--rose-light)"
          sub={`${period.debit_count} transaction${period.debit_count === 1 ? '' : 's'}`}>
          {deltas && <Delta pct={deltas.debit_pct} higherIsBetter={false} basis={deltas.basis} />}
        </Kpi>
        <Kpi icon={Scale} label="Net" value={inrSigned(net)} color={net >= 0 ? 'var(--emerald-light)' : 'var(--rose-light)'}
          sub={net >= 0 ? 'credit − debit (saved)' : 'credit − debit (overspent)'} />
      </div>
      {showSavings && (
        <div style={{ marginTop: 16 }}>
          <div className="dx-kpi-label"><PiggyBank size={13} />Savings rate</div>
          <div style={{ display: 'flex', alignItems: 'center', gap: 12, marginTop: 6 }}>
            <span className="dx-kpi-value" style={{ color: rateColor, margin: 0 }}>
              {rate === null || rate === undefined ? '—' : `${rate.toFixed(1)}%`}
            </span>
            <div className="dx-meter" style={{ flex: 1 }} aria-hidden="true">
              <span style={{ width: `${Math.max(0, Math.min(100, rate ?? 0))}%`, background: rateColor }} />
            </div>
          </div>
          <div className="dx-kpi-sub" style={{ marginTop: 6 }}>
            {rate === null || rate === undefined
              ? (period.credit_count + period.debit_count > 0 ? 'No income recorded this month, so a rate would be meaningless.' : 'Appears once this month has income.')
              : rate < 0 ? 'Spending is above income this month.' : "Share of this month's income you have kept."}
          </div>
        </div>
      )}
    </section>
  );
}

function Notice({ tone = '', icon: Icon, children, action }) {
  return (
    <div className={`dx-notice ${tone}`} role={tone === 'error' ? 'alert' : 'status'}>
      {Icon && <Icon size={16} style={{ flexShrink: 0, marginTop: 1 }} />}
      <div>{children}</div>
      {action}
    </div>
  );
}

/** Free hosting puts an idle server to sleep; its first answer can take a minute. Say so instead of looking stuck. */
function SlowStartHint() {
  const [slow, setSlow] = useState(false);
  useEffect(() => {
    const timer = setTimeout(() => setSlow(true), 6000);
    return () => clearTimeout(timer);
  }, []);
  if (!slow) return null;
  return (
    <Notice icon={WifiOff} tone="warn">
      The server was asleep and is waking up. This can take up to a minute the first time, then it is quick.
    </Notice>
  );
}

function DashboardSkeleton() {
  return (
    <div className="dx-page" aria-busy="true" aria-label="Loading your dashboard">
      <div className="panel dx-hero">
        <div><Skeleton width="140px" height="14px" /><div style={{ margin: '14px 0' }}><Skeleton width="260px" height="40px" /></div><Skeleton width="200px" height="12px" /></div>
        <div style={{ display: 'flex', flexDirection: 'column', gap: 12, justifyContent: 'center' }}><Skeleton height="10px" /><Skeleton width="70%" height="12px" /></div>
      </div>
      <div className="dx-grid-2"><div className="kpi-grid" style={{ margin: 0 }}><SkeletonCard /></div><div className="kpi-grid" style={{ margin: 0 }}><SkeletonCard /></div></div>
      <div className="panel"><Skeleton height="220px" /></div>
    </div>
  );
}

export default function Overview({ dashboard, loading, error, onRetry, onNavigate }) {
  if (!dashboard && loading) return <div className="page-container page-transition-wrapper"><SlowStartHint /><DashboardSkeleton /></div>;

  if (!dashboard) {
    return (
      <div className="page-container page-transition-wrapper">
        <div className="panel">
          <EmptyState
            icon={WifiOff}
            iconColor="var(--rose-light)"
            iconBg="var(--rose-bg)"
            title="We couldn't load your dashboard"
            description={error || 'The server did not respond. If it was asleep, it can take up to a minute to wake up.'}
            actionText="Try again"
            onAction={onRetry}
          />
        </div>
      </div>
    );
  }

  const { month, ytd, investments, trend, categories, largest, recurring, commitments, alerts, recent, excluded, data, unavailable } = dashboard;
  const vs = month.vs_last_month;

  if (!data.has_transactions) {
    return (
      <div className="page-container page-transition-wrapper">
        <div className="panel">
          <EmptyState
            icon={Receipt}
            title="Your dashboard is waiting for data"
            description="Search your transactions to bring them in, or let the phone app capture payments as they happen. Your income, spending and investments will show up here automatically."
            actionText="Go to Transactions"
            onAction={() => onNavigate('transactions')}
          />
        </div>
      </div>
    );
  }

  const invYtd = investments.ytd;
  const invMonth = investments.month;

  return (
    <div className="page-container page-transition-wrapper">
      <div className="dx-page">
        {error && (
          <Notice tone="warn" icon={AlertTriangle} action={<button className="btn btn-secondary" onClick={onRetry}><RefreshCw size={13} />Retry</button>}>
            Couldn't refresh just now, so these figures may be slightly out of date. {error}
          </Notice>
        )}

        {!data.has_month_data && (
          <Notice icon={CalendarClock}>
            Nothing has been recorded for {month.label} yet, so the monthly figures are zero. Year-to-date and history below are unaffected.
          </Notice>
        )}

        {/* 2 · Cash flow: month and year */}
        <div className="dx-section-title">Cash flow</div>
        <div className="dx-grid-2">
          <PeriodCard title={`This month · ${month.label}`} note="Actual, up to today" period={month} showSavings
            deltas={data.has_month_data || vs.previous_has_data ? { ...vs } : null} />
          <PeriodCard title={`Year to date · ${ytd.label}`} note="Actual, 1 Jan up to today" period={ytd} />
        </div>

        {/* 3 · Investments */}
        <div className="dx-section-title">Investments</div>
        <section className="panel" aria-label="Investments">
          <div className="dx-card-head">
            <span className="dx-card-title">Invested this year</span>
            <span className="dx-card-note">Money moved into investments. Not part of credit, debit or net.</span>
          </div>
          <div className="dx-grid-3">
            <Kpi icon={Landmark} label="Total SIP" value={inr(invYtd.sip)} color="var(--primary-light)"
              sub={`${inr(invMonth.sip)} this month · ${invYtd.sip_count} payment${invYtd.sip_count === 1 ? '' : 's'}`} />
            <Kpi icon={Rocket} label="Total IPO" value={inr(invYtd.ipo)} color="var(--cyan)"
              sub={`${inr(invMonth.ipo)} this month · ${invYtd.ipo_count} application${invYtd.ipo_count === 1 ? '' : 's'}`} />
            <Kpi icon={PiggyBank} label="All investments" value={inr(invYtd.total)} color="var(--text-primary)"
              sub={invYtd.other > 0 ? `includes ${inr(invYtd.other)} in other investments` : `${inr(invMonth.total)} this month`} />
          </div>
          {investments.allocation.length > 0 ? (
            <>
              <div className="dx-alloc" role="img" aria-label={`Allocation: ${investments.allocation.map((a) => `${a.label} ${a.percentage}%`).join(', ')}`}>
                {investments.allocation.map((a) => (
                  <span key={a.kind} style={{ width: `${a.percentage}%`, background: INVEST_COLORS[a.kind] }} title={`${a.label}: ${a.percentage}%`} />
                ))}
              </div>
              <div className="dx-legend">
                {investments.allocation.map((a) => (
                  <span key={a.kind}><i style={{ background: INVEST_COLORS[a.kind] }} />{a.label} {a.percentage}%</span>
                ))}
              </div>
            </>
          ) : (
            <div className="dx-kpi-sub" style={{ marginTop: 14 }}>No investments recorded this year.</div>
          )}
        </section>

        {/* 4 · Trend */}
        <div className="dx-section-title">Trends</div>
        <section className="panel" aria-label="Monthly cash flow trend">
          <div className="dx-card-head">
            <span className="dx-card-title">Monthly cash flow</span>
            <span className="dx-card-note">Last 12 months · actual · tap a month for the figures</span>
          </div>
          <CashFlowChart data={trend} currentKey={month.key} />
        </section>

        {/* 5 · Spending insights */}
        <div className="dx-split">
          <section className="panel" aria-label="Where the money went">
            <div className="dx-card-head">
              <span className="dx-card-title">Where {month.label.split(' ')[0]}'s money went</span>
              <span className="dx-card-note">{inr(month.debit)} spent</span>
            </div>
            {categories.length === 0 ? (
              <div className="dx-kpi-sub">No spending recorded this month yet.</div>
            ) : (
              <div className="dx-rows">
                {categories.map((c, i) => (
                  <div key={c.category}>
                    <div className="dx-row-top">
                      <span className="dx-row-name">{c.category} <span className="dx-muted" style={{ fontWeight: 400 }}>· {c.count}</span></span>
                      <span className="dx-row-amt">{inr(c.amount)} <span className="dx-muted" style={{ fontWeight: 400 }}>{c.percentage}%</span></span>
                    </div>
                    <div className="dx-row-bar"><span style={{ width: `${c.percentage}%`, background: CATEGORY_COLORS[i % CATEGORY_COLORS.length] }} /></div>
                  </div>
                ))}
              </div>
            )}
          </section>

          <section className="panel" aria-label="Largest transactions">
            <div className="dx-card-head">
              <span className="dx-card-title">Largest this month</span>
              <span className="dx-card-note">{dashboard.cards_counted === 'at_payment' ? 'Excludes transfers and card purchases' : 'Excludes transfers and card payments'}</span>
            </div>
            {largest.debits.length === 0 && largest.credits.length === 0 ? (
              <div className="dx-kpi-sub">Nothing yet this month.</div>
            ) : (
              <div className="dx-list">
                {largest.debits.slice(0, 3).map((t) => (
                  <div className="dx-item" key={`d${t.id}`}>
                    <div className="dx-item-main"><div className="dx-item-title">{t.merchant}</div><div className="dx-item-sub">{dayLabel(t.date)} · {t.category}</div></div>
                    <b className="dx-mono dx-neg">-{inr(t.amount)}</b>
                  </div>
                ))}
                {largest.credits.slice(0, 2).map((t) => (
                  <div className="dx-item" key={`c${t.id}`}>
                    <div className="dx-item-main"><div className="dx-item-title">{t.merchant}</div><div className="dx-item-sub">{dayLabel(t.date)} · income</div></div>
                    <b className="dx-mono dx-pos">+{inr(t.amount)}</b>
                  </div>
                ))}
              </div>
            )}
          </section>
        </div>

        {/* 6 · Commitments and alerts */}
        {(alerts.length > 0 || commitments.bills.length > 0 || commitments.subscriptions.length > 0 || recurring.count > 0) && (
          <>
            <div className="dx-section-title">Coming up &amp; alerts</div>
            <div className="dx-split">
              <section className="panel" aria-label="Upcoming commitments">
                <div className="dx-card-head">
                  <span className="dx-card-title">Upcoming commitments</span>
                  <button className="btn btn-secondary" style={{ padding: '4px 10px', fontSize: '0.72rem' }} onClick={() => onNavigate('bills')}>Bills →</button>
                </div>
                {commitments.bills.length === 0 && commitments.subscriptions.length === 0 ? (
                  <div className="dx-kpi-sub">No bills due in the next 30 days.</div>
                ) : (
                  <div className="dx-list">
                    {commitments.bills.map((b) => (
                      <div className="dx-item" key={`b${b.id}`}>
                        <div className="dx-item-main">
                          <div className="dx-item-title">{b.name}</div>
                          <div className="dx-item-sub">
                            Bill · {b.state === 'overdue' ? `${-b.days_left} day${b.days_left === -1 ? '' : 's'} overdue` : b.days_left === 0 ? 'due today' : `due ${dayLabel(b.due_date)} (${b.days_left}d)`}
                          </div>
                        </div>
                        <div style={{ textAlign: 'right' }}>
                          <b className="dx-mono">{inr(b.amount)}</b>
                          {b.state !== 'later' && <div><span className={`dx-pill ${b.state === 'overdue' ? 'high' : 'medium'}`}>{b.state === 'overdue' ? 'Overdue' : 'Due soon'}</span></div>}
                        </div>
                      </div>
                    ))}
                    {commitments.subscriptions.map((s) => (
                      <div className="dx-item" key={`s${s.name}`}>
                        <div className="dx-item-main"><div className="dx-item-title">{s.name}</div><div className="dx-item-sub">Subscription · renews in {s.days_left} day{s.days_left === 1 ? '' : 's'}</div></div>
                        <b className="dx-mono">{inr(s.amount)}</b>
                      </div>
                    ))}
                  </div>
                )}
                {recurring.count > 0 && (
                  <div className="dx-kpi-sub" style={{ marginTop: 12 }}>
                    <Repeat size={11} style={{ verticalAlign: '-1px' }} /> {recurring.count} active subscription{recurring.count === 1 ? '' : 's'} ≈ <b>{inr(recurring.monthly_total)}</b> a month
                  </div>
                )}
              </section>

              <section className="panel" aria-label="Alerts">
                <div className="dx-card-head"><span className="dx-card-title">Needs attention</span></div>
                {alerts.length === 0 ? (
                  <div className="dx-kpi-sub">All clear. Nothing unusual right now.</div>
                ) : (
                  <div className="dx-rows">
                    {alerts.map((a, i) => (
                      <div className={`dx-alert ${a.severity}`} key={`${a.kind}${i}`}>
                        <AlertTriangle size={15} style={{ flexShrink: 0, marginTop: 2 }} />
                        <div><b>{a.title}</b><span>{a.detail}</span></div>
                      </div>
                    ))}
                  </div>
                )}
              </section>
            </div>
          </>
        )}

        {/* 7 · Recent transactions */}
        <div className="dx-section-title">Recent activity</div>
        <section className="panel" aria-label="Recent transactions">
          <div className="dx-card-head">
            <span className="dx-card-title">Recent transactions</span>
            <div style={{ display: 'flex', gap: 8, flexWrap: 'wrap' }}>
              <button className="btn btn-secondary" style={{ padding: '6px 12px', fontSize: '0.76rem' }} onClick={() => onNavigate('transactions')}>View all →</button>
            </div>
          </div>
          <div className="table-wrapper" style={{ border: 'none' }}>
            <table className="dx-recent-table">
              <tbody>
                {recent.map((t) => (
                  <tr key={t.id}>
                    <td className="dx-mono dx-muted" style={{ whiteSpace: 'nowrap' }}>{dayLabel(t.date)}</td>
                    <td style={{ fontWeight: 600 }}>{t.merchant}</td>
                    <td><span className="dx-pill soft">{t.type === 'investment' ? 'Investment' : t.category}</span></td>
                    <td style={{ textAlign: 'right', fontWeight: 700, whiteSpace: 'nowrap' }} className="dx-mono">
                      <span className={t.type === 'credit' ? 'dx-pos' : ''}>{t.type === 'credit' ? '+' : '-'}{inr(t.amount)}</span>
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        </section>

        {/* 8 · Transparency */}
        <section className="panel dx-details" aria-label="How these numbers are calculated">
          <details>
            <summary>How these numbers are calculated</summary>
            <ul>
              <li><b>Credit, debit and net</b> count real money movement only. Net = credit − debit. "This month" and "Year to date" run up to today (Indian time); rows dated in the future are ignored.</li>
              {dashboard.cards_counted === 'at_payment' ? (
                <li><b>Not counted as spending or income:</b> transfers between your own accounts or wallets, and purchases made on a credit card. You chose to count cards when the bill is paid, so the bank debit that pays the card counts in the month it happens.
                  {excluded.total > 0 && <> This year that is <b>{inr(excluded.total)}</b> ({excluded.transfers_count} transfer{excluded.transfers_count === 1 ? '' : 's'} {inr(excluded.transfers)}, {excluded.card_purchases_count} card purchase{excluded.card_purchases_count === 1 ? '' : 's'} {inr(excluded.card_purchases)}).</>}
                  {' '}If a payment was made on a credit card but is not marked as one, use the card button on the Transactions page. You can change this in your profile.</li>
              ) : (
                <li><b>Not counted as spending or income:</b> transfers between your own accounts or wallets, and credit-card bill payments (the card purchases they settle are already counted).
                  {excluded.total > 0 && <> This year that is <b>{inr(excluded.total)}</b> ({excluded.transfers_count} transfer{excluded.transfers_count === 1 ? '' : 's'} {inr(excluded.transfers)}, {excluded.card_payments_count} card payment{excluded.card_payments_count === 1 ? '' : 's'} {inr(excluded.card_payments)}).</>}
                  {' '}If a transfer is miscounted, change its category to "Transfers" on the Transactions page.</li>
              )}
              <li><b>Investments</b> (SIPs, mutual funds, IPO applications) are shown separately and never reduce net. SIP vs IPO is read from the payee name.</li>
              <li><b>Bank statements</b> parsed from email are bills, not money leaving, so they are not in debit.</li>
              <li><b>Versus last month</b> compares the same number of days of each month ({vs.basis}), so early in the month you are not compared with a whole month.</li>
              <li><b>Savings rate</b> = (credit − debit) ÷ credit, shown only when there is income.</li>
            </ul>
            {unavailable.length > 0 && (
              <>
                <div className="dx-kpi-sub" style={{ marginTop: 14, fontWeight: 700 }}>Not shown, because it cannot be known reliably:</div>
                <ul>
                  {unavailable.map((u) => <li key={u.key}><b>{u.title}.</b> {u.reason}</li>)}
                </ul>
              </>
            )}
          </details>
        </section>
      </div>
    </div>
  );
}
