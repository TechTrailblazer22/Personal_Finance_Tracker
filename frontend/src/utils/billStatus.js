/** Bill due-date logic shared by the Bills page. Dates are local calendar days ('YYYY-MM-DD'). */

const pad = (n) => String(n).padStart(2, '0');

export function localDay(date = new Date()) {
  return `${date.getFullYear()}-${pad(date.getMonth() + 1)}-${pad(date.getDate())}`;
}

/** Whole days from `today` to `due` (negative when past); null when `due` is not a date. */
export function daysUntil(due, today = new Date()) {
  if (!/^\d{4}-\d{2}-\d{2}/.test(String(due || ''))) return null;
  const [y, m, d] = String(due).slice(0, 10).split('-').map(Number);
  const start = new Date(today.getFullYear(), today.getMonth(), today.getDate());
  return Math.round((new Date(y, m - 1, d) - start) / 86400000);
}

/** 'paid' | 'overdue' | 'soon' (due within 7 days) | 'pending'. The server stores only paid / pending. */
export function billState(bill, today = new Date()) {
  if (bill.status === 'paid') return 'paid';
  const days = daysUntil(bill.due_date, today);
  if (days === null) return 'pending';
  if (days < 0) return 'overdue';
  return days <= 7 ? 'soon' : 'pending';
}

/** Totals for the summary cards, computed from the same states the table shows. */
export function summarizeBills(items = [], today = new Date()) {
  const open = items.filter((b) => b.status !== 'paid');
  const states = open.map((b) => billState(b, today));
  const amount = (list) => list.reduce((sum, b) => sum + (Number(b.amount_due) || 0), 0);
  return {
    pendingCount: open.length,
    pendingAmount: amount(open),
    overdueCount: states.filter((s) => s === 'overdue').length,
    dueSoonCount: states.filter((s) => s === 'soon').length,
  };
}

/** Phrase for a due date: 'overdue by 3 days', 'due today', 'due in 4 days'. */
export function dueLabel(bill, today = new Date()) {
  const days = daysUntil(bill.due_date, today);
  if (bill.status === 'paid' || days === null) return '';
  if (days < 0) return `overdue by ${-days} day${days === -1 ? '' : 's'}`;
  if (days === 0) return 'due today';
  return `due in ${days} day${days === 1 ? '' : 's'}`;
}
