/**
 * Turns the payee page's period choice into API parameters.
 *
 *   { mode: 'all' }                                  -> {}
 *   { mode: 'month', month: '2026-09' }              -> { month: '2026-09' }
 *   { mode: 'range', from: '2026-09-01', to: '...' } -> { start_date, end_date }
 */
export function periodToParams(period) {
  if (!period) return {};
  if (period.mode === 'month' && period.month) return { month: period.month };
  if (period.mode === 'range') {
    const params = {};
    if (period.from) params.start_date = period.from;
    if (period.to) params.end_date = period.to;
    return params;
  }
  return {};
}

/** A message for an unusable custom range, or null when it is fine (open-ended ranges are fine). */
export function rangeProblem(from, to) {
  const valid = (d) => !d || /^\d{4}-\d{2}-\d{2}$/.test(d);
  if (!valid(from) || !valid(to)) return 'Use real dates.';
  if (from && to && to < from) return 'The end date is before the start date.';
  return null;
}

/** 'September 2026' for '2026-09'; anything unparsable comes back unchanged. */
export function monthName(yyyyMm) {
  const [y, m] = String(yyyyMm).split('-').map(Number);
  if (!y || !m) return String(yyyyMm);
  return new Date(y, m - 1, 1).toLocaleString('en-IN', { month: 'long', year: 'numeric' });
}

/** Human description of a period, for the summary banner. */
export function describePeriod(period) {
  if (!period || period.mode === 'all') return 'All time';
  if (period.mode === 'month') return monthName(period.month);
  const fmt = (d) => new Date(`${d}T00:00:00`).toLocaleDateString('en-IN', { day: 'numeric', month: 'short', year: 'numeric' });
  if (period.from && period.to) return `${fmt(period.from)} – ${fmt(period.to)}`;
  if (period.from) return `Since ${fmt(period.from)}`;
  if (period.to) return `Until ${fmt(period.to)}`;
  return 'All time';
}
