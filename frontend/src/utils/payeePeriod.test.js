import { test } from 'node:test';
import assert from 'node:assert/strict';
import { describePeriod, periodToParams, rangeProblem } from './payeePeriod.js';

test('all time sends no date parameters', () => {
  assert.deepEqual(periodToParams({ mode: 'all' }), {});
  assert.deepEqual(periodToParams(undefined), {});
});

test('a month sends only the month', () => {
  assert.deepEqual(periodToParams({ mode: 'month', month: '2026-09', from: '2026-01-01' }), { month: '2026-09' });
});

test('a custom range sends both ends, and open-ended ranges send one', () => {
  assert.deepEqual(periodToParams({ mode: 'range', from: '2026-09-01', to: '2026-10-15' }), { start_date: '2026-09-01', end_date: '2026-10-15' });
  assert.deepEqual(periodToParams({ mode: 'range', from: '2026-09-01', to: '' }), { start_date: '2026-09-01' });
  assert.deepEqual(periodToParams({ mode: 'range', from: '', to: '2026-10-15' }), { end_date: '2026-10-15' });
});

test('a month period with no month selected falls back to all time', () => {
  assert.deepEqual(periodToParams({ mode: 'month', month: '' }), {});
});

test('range validation', () => {
  assert.equal(rangeProblem('2026-09-01', '2026-10-01'), null);
  assert.equal(rangeProblem('2026-09-01', '2026-09-01'), null);
  assert.equal(rangeProblem('', '2026-10-01'), null);
  assert.equal(rangeProblem('2026-10-02', '2026-10-01'), 'The end date is before the start date.');
  assert.equal(rangeProblem('01/10/2026', ''), 'Use real dates.');
});

test('descriptions read naturally', () => {
  assert.equal(describePeriod({ mode: 'all' }), 'All time');
  assert.match(describePeriod({ mode: 'month', month: '2026-09' }), /September 2026/);
  assert.match(describePeriod({ mode: 'range', from: '2026-09-01', to: '2026-09-30' }), /1 Sept?.* 2026 – 30 Sept?.* 2026/);
  assert.match(describePeriod({ mode: 'range', from: '2026-09-01', to: '' }), /^Since /);
});
