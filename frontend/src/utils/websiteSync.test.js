import test from 'node:test';
import assert from 'node:assert/strict';

import {
  compareServerInstance, loadSavedInstance, saveInstance, INSTANCE_KEY,
  rememberResetNotice, hasResetNotice, clearResetNotice,
} from './serverReset.js';
import { snapshotOf, compareSnapshots } from './dataVersion.js';
import { channelOf, matchesChannelTab } from './channels.js';
import { phoneSummary } from './phoneSync.js';

const memoryStorage = () => {
  const data = new Map();
  return { getItem: (k) => data.get(k) ?? null, setItem: (k, v) => data.set(k, v), removeItem: (k) => data.delete(k), data };
};

test('a changed database id means the server was reset', () => {
  assert.equal(compareServerInstance(null, 'abc'), 'first');
  assert.equal(compareServerInstance('abc', 'abc'), 'same');
  assert.equal(compareServerInstance('abc', 'xyz'), 'reset');
});

test('no id from the server is never treated as a reset', () => {
  assert.equal(compareServerInstance('abc', null), 'unknown');
  assert.equal(compareServerInstance('abc', ''), 'unknown');
  assert.equal(compareServerInstance(null, undefined), 'unknown');
});

test('the saved database id survives between visits and tolerates blocked storage', () => {
  const storage = memoryStorage();
  assert.equal(loadSavedInstance(storage), null);
  saveInstance('abc', storage);
  assert.equal(storage.data.get(INSTANCE_KEY), 'abc');
  assert.equal(loadSavedInstance(storage), 'abc');
  saveInstance(null, storage); // nothing to remember
  assert.equal(loadSavedInstance(storage), 'abc');
  const blocked = { getItem: () => { throw new Error('denied'); }, setItem: () => { throw new Error('denied'); } };
  assert.equal(loadSavedInstance(blocked), null);
  assert.doesNotThrow(() => saveInstance('abc', blocked));
});

test('a new bill is noticed through the data version although the transaction count is the same', () => {
  const before = snapshotOf({ data_version: 'v1', stats: { transactions: 10 } });
  const after = snapshotOf({ data_version: 'v2', stats: { transactions: 10 } });
  assert.deepEqual(compareSnapshots(before, after), { changed: true, added: 0 });
});

test('new transactions are counted and make the page refresh', () => {
  const before = snapshotOf({ data_version: 'v1', stats: { transactions: 10 } });
  const after = snapshotOf({ data_version: 'v2', stats: { transactions: 14 } });
  assert.deepEqual(compareSnapshots(before, after), { changed: true, added: 4 });
});

test('nothing changed means no refresh, and removals are never reported as additions', () => {
  const same = snapshotOf({ data_version: 'v1', stats: { transactions: 10 } });
  assert.deepEqual(compareSnapshots(same, { ...same }), { changed: false, added: 0 });
  const fewer = snapshotOf({ data_version: 'v3', stats: { transactions: 7 } });
  assert.deepEqual(compareSnapshots(same, fewer), { changed: true, added: 0 });
});

test('an older server without a data version falls back to the transaction count', () => {
  const before = snapshotOf({ stats: { transactions: 10 } });
  assert.deepEqual(compareSnapshots(before, snapshotOf({ stats: { transactions: 10 } })), { changed: false, added: 0 });
  assert.deepEqual(compareSnapshots(before, snapshotOf({ stats: { transactions: 12 } })), { changed: true, added: 2 });
});

test('the first report is never a change, and a failed probe is ignored', () => {
  assert.deepEqual(compareSnapshots(null, snapshotOf({ data_version: 'v1', stats: { transactions: 3 } })), { changed: false, added: 0 });
  assert.deepEqual(compareSnapshots(snapshotOf({ data_version: 'v1', stats: { transactions: 3 } }), null), { changed: false, added: 0 });
  assert.deepEqual(snapshotOf(null), { version: null, transactions: null });
});

test('every source maps to one channel, SMS included', () => {
  assert.equal(channelOf('sms'), 'sms');
  assert.equal(channelOf('notification'), 'push');
  assert.equal(channelOf('email'), 'email');
  assert.equal(channelOf('Gmail'), 'email');
  assert.equal(channelOf('notification, email'), 'unified');
  assert.equal(channelOf('sms, email'), 'unified');
  assert.equal(channelOf('both'), 'unified');
  assert.equal(channelOf('sms, notification'), 'push');
  assert.equal(channelOf('manual'), 'other');
  assert.equal(channelOf(undefined), 'other');
});

test('an SMS row appears under the SMS tab, not under push, and always under All', () => {
  assert.equal(matchesChannelTab('sms', 'sms'), true);
  assert.equal(matchesChannelTab('notification', 'sms'), false);
  assert.equal(matchesChannelTab('email', 'sms'), false);
  assert.equal(matchesChannelTab('all', 'sms'), true);
  assert.equal(matchesChannelTab('notification', 'notification'), true);
  assert.equal(matchesChannelTab('unified', 'notification, email'), true);
  assert.equal(matchesChannelTab('email', 'notification, email'), false);
});

test('the phone widget says what is happening in plain words', () => {
  assert.equal(phoneSummary(null).tone, 'connecting');
  const pending = phoneSummary({ status: 'pending', last_seen_str: 'Never', sms_count: 0, notification_count: 0 });
  assert.equal(pending.headline, 'Waiting for your phone');
  assert.match(pending.detail, /sign in with this account/);
  assert.equal(pending.counts, '');

  const active = phoneSummary({ status: 'active', last_seen_str: 'Oct 27, 06:30 (2h ago)', sms_count: 120, notification_count: 1 });
  assert.equal(active.tone, 'active');
  assert.equal(active.detail, 'Last sync: Oct 27, 06:30 (2h ago)');
  assert.equal(active.counts, '120 transactions from SMS · 1 transaction from notifications');

  assert.equal(phoneSummary({ status: 'active', last_seen_str: 'x', sms_count: 5, notification_count: 0 }).counts, '5 transactions from SMS');
  assert.equal(phoneSummary({ status: 'warning', last_seen_str: 'x' }).headline, 'Phone not synced for over a week');
  assert.equal(phoneSummary({ status: 'something-new' }).tone, 'idle');
});

test('the reset notice stays until it is dismissed', () => {
  const storage = memoryStorage();
  assert.equal(hasResetNotice(storage), false);
  rememberResetNotice(storage);
  assert.equal(hasResetNotice(storage), true); // still there after a reload
  clearResetNotice(storage);
  assert.equal(hasResetNotice(storage), false);
  const blocked = { getItem: () => { throw new Error('denied'); }, setItem: () => { throw new Error('denied'); }, removeItem: () => { throw new Error('denied'); } };
  assert.equal(hasResetNotice(blocked), false);
  assert.doesNotThrow(() => { rememberResetNotice(blocked); clearResetNotice(blocked); });
});
