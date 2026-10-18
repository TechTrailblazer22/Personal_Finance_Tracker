import test from 'node:test';
import assert from 'node:assert/strict';
import {
  DEFAULT_FILTERS,
  describeDate,
  describeFilters,
  filtersToParams,
  hasActiveFilters,
  isoDay,
  monthsBefore,
  validateFilters,
  yearOptions,
} from './searchFilters.js';

const TODAY = new Date(2026, 9, 18); // 18 Oct 2026 (local)
const f = (over) => ({ ...DEFAULT_FILTERS, ...over });

test('days are formatted in local time, not shifted through UTC', () => {
  assert.equal(isoDay(new Date(2026, 0, 1, 0, 5)), '2026-01-01');
  assert.equal(isoDay(new Date(2026, 11, 31, 23, 55)), '2026-12-31');
});

test('rolling windows start on the same day-of-month, clamped for short months', () => {
  assert.equal(isoDay(monthsBefore(TODAY, 1)), '2026-09-18');
  assert.equal(isoDay(monthsBefore(TODAY, 2)), '2026-08-18');
  assert.equal(isoDay(monthsBefore(new Date(2026, 2, 31), 1)), '2026-02-28');
  assert.equal(isoDay(monthsBefore(new Date(2024, 2, 31), 1)), '2024-02-29'); // leap year
  assert.equal(isoDay(monthsBefore(new Date(2026, 0, 15), 2)), '2025-11-15'); // across the new year
});

test('Last 1 Month and Last 2 Months become inclusive start/end dates', () => {
  assert.deepEqual(filtersToParams(f({ dateMode: 'last1' }), TODAY), { start_date: '2026-09-18', end_date: '2026-10-18' });
  assert.deepEqual(filtersToParams(f({ dateMode: 'last2' }), TODAY), { start_date: '2026-08-18', end_date: '2026-10-18' });
});

test('a specific month needs a month AND a year, and can be historical', () => {
  assert.deepEqual(filtersToParams(f({ dateMode: 'month', month: '9', year: '2025' }), TODAY), { month: '2025-09' });
  assert.deepEqual(filtersToParams(f({ dateMode: 'month', month: '12', year: '2024' }), TODAY), { month: '2024-12' });
  assert.ok(validateFilters(f({ dateMode: 'month', month: '9' }), TODAY).year);
  assert.ok(validateFilters(f({ dateMode: 'month', year: '2025' }), TODAY).month);
});

test('a month in the future is refused, the current month is fine', () => {
  assert.ok(validateFilters(f({ dateMode: 'month', month: '11', year: '2026' }), TODAY).month);
  assert.ok(validateFilters(f({ dateMode: 'month', month: '1', year: '2027' }), TODAY).month);
  assert.deepEqual(validateFilters(f({ dateMode: 'month', month: '10', year: '2026' }), TODAY), {});
});

test('custom ranges: either end may be open, an inverted or unreal range is refused', () => {
  assert.deepEqual(filtersToParams(f({ dateMode: 'range', from: '2026-09-01', to: '2026-09-30' }), TODAY), { start_date: '2026-09-01', end_date: '2026-09-30' });
  assert.deepEqual(filtersToParams(f({ dateMode: 'range', from: '2026-09-01' }), TODAY), { start_date: '2026-09-01' });
  assert.deepEqual(filtersToParams(f({ dateMode: 'range', to: '2026-09-30' }), TODAY), { end_date: '2026-09-30' });
  assert.deepEqual(validateFilters(f({ dateMode: 'range', from: '2026-09-01' }), TODAY), {});
  assert.ok(validateFilters(f({ dateMode: 'range', from: '2026-09-30', to: '2026-09-01' }), TODAY).to);
  assert.ok(validateFilters(f({ dateMode: 'range', from: '2026-02-30' }), TODAY).from);
  assert.ok(validateFilters(f({ dateMode: 'range' }), TODAY).from);
  assert.deepEqual(validateFilters(f({ dateMode: 'range', from: '2026-09-05', to: '2026-09-05' }), TODAY), {}); // a single day
});

test('all criteria are sent together, never one replacing another', () => {
  const params = filtersToParams(
    f({ dateMode: 'last1', merchant: '  swiggy ', type: 'debit', category: 'Food', source: 'sms', account: 'XX1234', minAmount: '200', maxAmount: '1500' }),
    TODAY,
  );
  assert.deepEqual(params, {
    start_date: '2026-09-18',
    end_date: '2026-10-18',
    merchant: 'swiggy',
    type: 'debit',
    category: 'Food',
    source: 'sms',
    account: '1234',
    min_amount: 200,
    max_amount: 1500,
  });
});

test('untouched filters send nothing', () => {
  assert.deepEqual(filtersToParams(DEFAULT_FILTERS, TODAY), {});
});

test('amount range checks', () => {
  assert.deepEqual(validateFilters(f({ minAmount: '0', maxAmount: '0' }), TODAY), {});
  assert.deepEqual(validateFilters(f({ minAmount: '100', maxAmount: '100' }), TODAY), {});
  assert.ok(validateFilters(f({ minAmount: '500', maxAmount: '100' }), TODAY).maxAmount);
  assert.ok(validateFilters(f({ minAmount: '-5' }), TODAY).minAmount);
  assert.ok(validateFilters(f({ maxAmount: 'abc' }), TODAY).maxAmount);
});

test('account must be exactly four digits once decoration is removed', () => {
  assert.deepEqual(validateFilters(f({ account: '1234' }), TODAY), {});
  assert.deepEqual(validateFilters(f({ account: 'XX 5678' }), TODAY), {});
  assert.ok(validateFilters(f({ account: '12' }), TODAY).account);
  assert.ok(validateFilters(f({ account: '12345' }), TODAY).account);
});

test('the date criterion is always described, so the scope is never hidden', () => {
  assert.equal(describeFilters(DEFAULT_FILTERS, TODAY)[0].label, 'All time');
  assert.match(describeDate(f({ dateMode: 'last1' }), TODAY), /^Last 1 Month \(.*2026.* – .*2026.*\)$/);
  assert.equal(describeDate(f({ dateMode: 'month', month: '9', year: '2025' }), TODAY), 'September 2025');
  const chips = describeFilters(f({ merchant: 'zomato', minAmount: '100' }), TODAY).map((c) => c.key);
  assert.deepEqual(chips, ['date', 'merchant', 'amount']);
});

test('clear-filters availability and year choices', () => {
  assert.equal(hasActiveFilters(DEFAULT_FILTERS), false);
  assert.equal(hasActiveFilters(f({ merchant: 'x' })), true);
  assert.equal(hasActiveFilters(f({ dateMode: 'last1' })), true);
  const years = yearOptions(TODAY, 10);
  assert.equal(years[0], 2026);
  assert.equal(years.at(-1), 2016);
});
