/**
 * The transaction search form: what the user typed (a "draft") -> validation -> API parameters.
 *
 * Date semantics:
 *  - "Last 1 Month" / "Last 2 Months" are ROLLING windows: from the same day-of-month 1 (or 2) months ago
 *    through today, both ends included (today 18 Oct -> 18 Sep to 18 Oct). A day that does not exist in
 *    the earlier month (31 Mar -> "Feb 31") is clamped to that month's last day.
 *  - "Specific Month" is a CALENDAR month (1st to last day), picked by month AND year, so history works.
 *  - "Custom Date Range" is from/to inclusive; either end may be left open.
 * Every date is a local calendar day (never converted through UTC, which would shift the day).
 */

export const DATE_MODES = [
  { value: 'all', label: 'All time' },
  { value: 'last1', label: 'Last 1 Month' },
  { value: 'last2', label: 'Last 2 Months' },
  { value: 'month', label: 'Specific Month' },
  { value: 'range', label: 'Custom Date Range' },
];

export const MONTH_NAMES = [
  'January', 'February', 'March', 'April', 'May', 'June',
  'July', 'August', 'September', 'October', 'November', 'December',
];

export const DEFAULT_FILTERS = Object.freeze({
  dateMode: 'all',
  month: '', // '1'..'12'
  year: '',
  from: '',
  to: '',
  merchant: '',
  type: 'All',
  category: 'All',
  source: 'All',
  account: '',
  minAmount: '',
  maxAmount: '',
});

const pad = (n) => String(n).padStart(2, '0');

/** Local calendar day as 'YYYY-MM-DD'. */
export function isoDay(date) {
  return `${date.getFullYear()}-${pad(date.getMonth() + 1)}-${pad(date.getDate())}`;
}

/** The same day-of-month `months` earlier, clamped to the end of a shorter month. */
export function monthsBefore(today, months) {
  const first = new Date(today.getFullYear(), today.getMonth() - months, 1);
  const lastDay = new Date(first.getFullYear(), first.getMonth() + 1, 0).getDate();
  return new Date(first.getFullYear(), first.getMonth(), Math.min(today.getDate(), lastDay));
}

const isRealDay = (text) => {
  if (!/^\d{4}-\d{2}-\d{2}$/.test(text)) return false;
  const [y, m, d] = text.split('-').map(Number);
  const date = new Date(y, m - 1, d);
  return date.getFullYear() === y && date.getMonth() === m - 1 && date.getDate() === d;
};

const digitsOf = (text) => String(text || '').replace(/\D/g, '');

/** Years offered for "Specific Month": this year back `span` years. */
export function yearOptions(today = new Date(), span = 10) {
  return Array.from({ length: span + 1 }, (_, i) => today.getFullYear() - i);
}

/** { field: 'message' } for everything wrong with the draft; {} when it can be searched. */
export function validateFilters(f, today = new Date()) {
  const errors = {};

  if (f.dateMode === 'month') {
    const month = Number(f.month);
    const year = Number(f.year);
    if (!month) errors.month = 'Choose a month.';
    if (!year) errors.year = 'Choose a year.';
    if (month && year && (year > today.getFullYear() || (year === today.getFullYear() && month > today.getMonth() + 1))) {
      errors.month = 'That month has not happened yet.';
    }
  }

  if (f.dateMode === 'range') {
    if (f.from && !isRealDay(f.from)) errors.from = 'Use a real date.';
    if (f.to && !isRealDay(f.to)) errors.to = 'Use a real date.';
    if (!errors.from && !errors.to) {
      if (!f.from && !f.to) errors.from = 'Pick a start or an end date.';
      else if (f.from && f.to && f.to < f.from) errors.to = 'The end date is before the start date.';
    }
  }

  const min = f.minAmount === '' ? null : Number(f.minAmount);
  const max = f.maxAmount === '' ? null : Number(f.maxAmount);
  if (min !== null && (!Number.isFinite(min) || min < 0)) errors.minAmount = 'Enter an amount of 0 or more.';
  if (max !== null && (!Number.isFinite(max) || max < 0)) errors.maxAmount = 'Enter an amount of 0 or more.';
  if (!errors.minAmount && !errors.maxAmount && min !== null && max !== null && max < min) {
    errors.maxAmount = 'Maximum is below the minimum.';
  }

  if (f.account.trim() && digitsOf(f.account).length !== 4) errors.account = 'Enter the last 4 digits.';

  return errors;
}

/** The date part of the query: { month } | { start_date, end_date } | {}. */
export function dateParams(f, today = new Date()) {
  if (f.dateMode === 'last1' || f.dateMode === 'last2') {
    const months = f.dateMode === 'last1' ? 1 : 2;
    return { start_date: isoDay(monthsBefore(today, months)), end_date: isoDay(today) };
  }
  if (f.dateMode === 'month' && f.month && f.year) return { month: `${f.year}-${pad(Number(f.month))}` };
  if (f.dateMode === 'range') {
    const params = {};
    if (f.from) params.start_date = f.from;
    if (f.to) params.end_date = f.to;
    return params;
  }
  return {};
}

/** Everything the API needs, combining all criteria. Call validateFilters first. */
export function filtersToParams(f, today = new Date()) {
  const params = { ...dateParams(f, today) };
  if (f.merchant.trim()) params.merchant = f.merchant.trim();
  if (f.type !== 'All') params.type = f.type;
  if (f.category !== 'All') params.category = f.category;
  if (f.source !== 'All') params.source = f.source;
  if (f.account.trim()) params.account = digitsOf(f.account);
  if (f.minAmount !== '') params.min_amount = Number(f.minAmount);
  if (f.maxAmount !== '') params.max_amount = Number(f.maxAmount);
  return params;
}

const shortDay = (iso) =>
  new Date(`${iso}T00:00:00`).toLocaleDateString('en-IN', { day: 'numeric', month: 'short', year: 'numeric' });

/** Human description of the date criterion, e.g. 'Rolling 18 Sep 2026 – 18 Oct 2026'. */
export function describeDate(f, today = new Date()) {
  const p = dateParams(f, today);
  if (f.dateMode === 'last1' || f.dateMode === 'last2') {
    return `${f.dateMode === 'last1' ? 'Last 1 Month' : 'Last 2 Months'} (${shortDay(p.start_date)} – ${shortDay(p.end_date)})`;
  }
  if (f.dateMode === 'month' && p.month) return `${MONTH_NAMES[Number(f.month) - 1]} ${f.year}`;
  if (f.dateMode === 'range') {
    if (p.start_date && p.end_date) return `${shortDay(p.start_date)} – ${shortDay(p.end_date)}`;
    if (p.start_date) return `Since ${shortDay(p.start_date)}`;
    if (p.end_date) return `Until ${shortDay(p.end_date)}`;
  }
  return 'All time';
}

/** Chips for the active criteria: [{ key, label }]. The date is always listed so the scope is explicit. */
export function describeFilters(f, today = new Date()) {
  const chips = [{ key: 'date', label: describeDate(f, today) }];
  if (f.merchant.trim()) chips.push({ key: 'merchant', label: `Merchant contains “${f.merchant.trim()}”` });
  if (f.type !== 'All') chips.push({ key: 'type', label: `Type: ${f.type}` });
  if (f.category !== 'All') chips.push({ key: 'category', label: `Category: ${f.category}` });
  if (f.source !== 'All') chips.push({ key: 'source', label: `Source: ${f.source}` });
  if (f.account.trim()) chips.push({ key: 'account', label: `Account ••${digitsOf(f.account)}` });
  if (f.minAmount !== '' && f.maxAmount !== '') chips.push({ key: 'amount', label: `₹${f.minAmount} – ₹${f.maxAmount}` });
  else if (f.minAmount !== '') chips.push({ key: 'amount', label: `At least ₹${f.minAmount}` });
  else if (f.maxAmount !== '') chips.push({ key: 'amount', label: `At most ₹${f.maxAmount}` });
  return chips;
}

/** True when the search differs from the untouched form (so "Clear filters" has something to do). */
export function hasActiveFilters(f) {
  return Object.keys(DEFAULT_FILTERS).some((k) => String(f[k]) !== String(DEFAULT_FILTERS[k]));
}
