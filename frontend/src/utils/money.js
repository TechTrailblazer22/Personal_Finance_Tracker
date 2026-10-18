/** Rupee formatting with Indian digit grouping (12,34,567.89). */

const grouped = (n, decimals) =>
  Math.abs(Number(n) || 0).toLocaleString('en-IN', { minimumFractionDigits: decimals, maximumFractionDigits: decimals });

/** '₹1,23,456.00'. Negative numbers get a leading minus: '-₹500.00'. */
export function inr(value, decimals = 2) {
  const n = Number(value) || 0;
  const text = `₹${grouped(n, decimals)}`;
  return n < 0 && Number(grouped(n, decimals).replace(/,/g, '')) !== 0 ? `-${text}` : text;
}

/** Signed: '+₹500.00' / '-₹500.00' / '₹0.00'. */
export function inrSigned(value, decimals = 2) {
  const n = Number(value) || 0;
  if (Number(grouped(n, decimals).replace(/,/g, '')) === 0) return inr(0, decimals);
  return `${n > 0 ? '+' : '-'}₹${grouped(n, decimals)}`;
}

/** Short form for tight spaces (chart axes): ₹950, ₹12.5K, ₹3.2L, ₹1.4Cr. */
export function inrCompact(value) {
  const n = Math.abs(Number(value) || 0);
  const sign = Number(value) < 0 ? '-' : '';
  const trim = (x) => String(Number(x.toFixed(1)));
  if (n >= 1e7) return `${sign}₹${trim(n / 1e7)}Cr`;
  if (n >= 1e5) return `${sign}₹${trim(n / 1e5)}L`;
  if (n >= 1e3) return `${sign}₹${trim(n / 1e3)}K`;
  return `${sign}₹${Math.round(n)}`;
}

/** '+11.1%' / '-4.0%'; null/undefined (nothing to compare with) gives an empty string. */
export function percentChange(value) {
  if (value === null || value === undefined || Number.isNaN(Number(value))) return '';
  const n = Number(value);
  return `${n > 0 ? '+' : n < 0 ? '-' : ''}${Math.abs(n).toFixed(1)}%`;
}
