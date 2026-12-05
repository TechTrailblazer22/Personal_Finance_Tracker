import test from 'node:test';
import assert from 'node:assert/strict';

import { DEFAULT_FILTERS } from './searchFilters.js';
import { describePhoneRequest, describeWindow, isFinished, phoneWindow, pollDelay } from './phoneSyncRequest.js';

const TODAY = new Date(2026, 9, 18); // 18 Oct 2026
const filters = (over) => ({ ...DEFAULT_FILTERS, ...over });

test('a calendar month is asked for from its first to its last day', () => {
  assert.deepEqual(phoneWindow(filters({ dateMode: 'month', month: '10', year: '2026' }), TODAY), {
    start_date: '2026-10-01',
    end_date: '2026-10-31',
  });
  assert.deepEqual(phoneWindow(filters({ dateMode: 'month', month: '2', year: '2028' }), TODAY), {
    start_date: '2028-02-01',
    end_date: '2028-02-29', // a leap year
  });
  assert.deepEqual(phoneWindow(filters({ dateMode: 'month', month: '12', year: '2026' }), TODAY), {
    start_date: '2026-12-01',
    end_date: '2026-12-31',
  });
});

test('the rolling presets and custom ranges are passed through', () => {
  assert.deepEqual(phoneWindow(filters({ dateMode: 'last1' }), TODAY), { start_date: '2026-09-18', end_date: '2026-10-18' });
  assert.deepEqual(phoneWindow(filters({ dateMode: 'range', from: '2026-10-01', to: '2026-10-10' }), TODAY), {
    start_date: '2026-10-01',
    end_date: '2026-10-10',
  });
});

test('an open end is left out, and no date at all means everything', () => {
  assert.deepEqual(phoneWindow(filters({ dateMode: 'range', from: '2026-10-01', to: '' }), TODAY), { start_date: '2026-10-01' });
  assert.deepEqual(phoneWindow(filters({ dateMode: 'range', from: '', to: '2026-10-10' }), TODAY), { end_date: '2026-10-10' });
  assert.deepEqual(phoneWindow(DEFAULT_FILTERS, TODAY), {});
});

test('a period is described in words', () => {
  assert.equal(describeWindow({}), 'all time');
  assert.match(describeWindow({ start_date: '2026-10-01' }), /^since 1 Oct 2026$/);
  assert.match(describeWindow({ end_date: '2026-10-10' }), /^until 10 Oct 2026$/);
  assert.match(describeWindow({ start_date: '2026-10-01', end_date: '2026-10-10' }), /^1 Oct 2026 – 10 Oct 2026$/);
  assert.match(describeWindow({ start_date: '2026-10-05', end_date: '2026-10-05' }), /^5 Oct 2026$/);
});

const asked = { start_date: '2026-10-01', end_date: '2026-10-18' };

test('nothing is said before anything is asked, or when no phone is connected', () => {
  assert.equal(describePhoneRequest(null).tone, 'none');
  assert.equal(describePhoneRequest({ status: 'unavailable', reason: 'no_phone' }).tone, 'none');
});

test('a listening phone is "working", a silent one is "waiting" and told to open the app', () => {
  const working = describePhoneRequest({ ...asked, status: 'pending', phone_online: true });
  assert.equal(working.tone, 'working');
  assert.match(working.text, /Asking your phone/);

  const claimed = describePhoneRequest({ ...asked, status: 'claimed', phone_online: true });
  assert.equal(claimed.tone, 'working');
  assert.match(claimed.text, /is checking its messages/);

  const waiting = describePhoneRequest({ ...asked, status: 'pending', phone_online: false });
  assert.equal(waiting.tone, 'waiting');
  assert.match(waiting.text, /Open the Finance Tracker app/);
  assert.equal(waiting.canRetry, false);
});

test('a finished request says how many came in, with the right plural', () => {
  assert.match(describePhoneRequest({ ...asked, status: 'done', imported: 1 }).text, /found 1 new transaction for/);
  assert.match(describePhoneRequest({ ...asked, status: 'done', imported: 12 }).text, /found 12 new transactions for/);
  assert.match(describePhoneRequest({ ...asked, status: 'done', imported: 0 }).text, /nothing new/);
});

test('a failure gives the phone\'s reason and offers a retry', () => {
  const failed = describePhoneRequest({ ...asked, status: 'failed', message: 'SMS access is off' });
  assert.equal(failed.tone, 'failed');
  assert.match(failed.text, /SMS access is off/);
  assert.equal(failed.canRetry, true);
  assert.equal(describePhoneRequest({ ...asked, status: 'failed' }).text.endsWith('.'), true);
  assert.equal(describePhoneRequest({ ...asked, status: 'expired' }).canRetry, true);
});

test('only done, failed, expired, unavailable and error end the watching', () => {
  for (const status of ['done', 'failed', 'expired', 'unavailable', 'error']) assert.equal(isFinished({ status }), true, status);
  for (const status of ['pending', 'claimed']) assert.equal(isFinished({ status }), false, status);
  assert.equal(isFinished(null), false);
});

test('polling starts quick and relaxes', () => {
  assert.ok(pollDelay(0) < pollDelay(60_000));
  assert.ok(pollDelay(60_000) < pollDelay(600_000));
});
