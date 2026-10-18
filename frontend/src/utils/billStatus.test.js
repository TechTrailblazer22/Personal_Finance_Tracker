import test from 'node:test';
import assert from 'node:assert/strict';
import { billState, daysUntil, dueLabel, localDay, summarizeBills } from './billStatus.js';

const TODAY = new Date(2026, 9, 18, 23, 30); // late evening must not tip into the next day

test('days until a due date, in local calendar days', () => {
  assert.equal(daysUntil('2026-10-18', TODAY), 0);
  assert.equal(daysUntil('2026-10-25', TODAY), 7);
  assert.equal(daysUntil('2026-10-15', TODAY), -3);
  assert.equal(daysUntil('2027-01-01', TODAY), 75);
  assert.equal(daysUntil('', TODAY), null);
  assert.equal(daysUntil('soon', TODAY), null);
  assert.equal(daysUntil(undefined, TODAY), null);
});

test('state is derived from the due date, not trusted from the server', () => {
  assert.equal(billState({ status: 'pending', due_date: '2026-10-15' }, TODAY), 'overdue');
  assert.equal(billState({ status: 'pending', due_date: '2026-10-18' }, TODAY), 'soon');
  assert.equal(billState({ status: 'pending', due_date: '2026-10-25' }, TODAY), 'soon');
  assert.equal(billState({ status: 'pending', due_date: '2026-10-26' }, TODAY), 'pending');
  assert.equal(billState({ status: 'paid', due_date: '2026-10-01' }, TODAY), 'paid');
  assert.equal(billState({ status: 'pending', due_date: 'garbage' }, TODAY), 'pending');
});

test('summary counts only unpaid bills and uses the same states', () => {
  const s = summarizeBills(
    [
      { status: 'pending', due_date: '2026-10-15', amount_due: 100 },
      { status: 'pending', due_date: '2026-10-20', amount_due: 250.5 },
      { status: 'pending', due_date: '2026-12-01', amount_due: 50 },
      { status: 'paid', due_date: '2026-10-01', amount_due: 9999 },
    ],
    TODAY,
  );
  assert.deepEqual(s, { pendingCount: 3, pendingAmount: 400.5, overdueCount: 1, dueSoonCount: 1 });
  assert.deepEqual(summarizeBills([], TODAY), { pendingCount: 0, pendingAmount: 0, overdueCount: 0, dueSoonCount: 0 });
});

test('due labels read naturally', () => {
  assert.equal(dueLabel({ status: 'pending', due_date: '2026-10-15' }, TODAY), 'overdue by 3 days');
  assert.equal(dueLabel({ status: 'pending', due_date: '2026-10-17' }, TODAY), 'overdue by 1 day');
  assert.equal(dueLabel({ status: 'pending', due_date: '2026-10-18' }, TODAY), 'due today');
  assert.equal(dueLabel({ status: 'pending', due_date: '2026-10-19' }, TODAY), 'due in 1 day');
  assert.equal(dueLabel({ status: 'paid', due_date: '2026-10-19' }, TODAY), '');
});

test('local day formatting', () => {
  assert.equal(localDay(new Date(2026, 0, 5)), '2026-01-05');
});
