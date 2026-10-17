import { test } from 'node:test';
import assert from 'node:assert/strict';
import { createLatestGate } from './latestRequest.js';

test('only the most recently started request is current', () => {
  const gate = createLatestGate();
  const october = gate.begin();
  const september = gate.begin();
  assert.equal(gate.isLatest(october), false);
  assert.equal(gate.isLatest(september), true);
});

test('a slow old response cannot overwrite a newer one', async () => {
  const gate = createLatestGate();
  let shown = null;
  const load = (month, delayMs) => {
    const id = gate.begin();
    return new Promise((resolve) => setTimeout(resolve, delayMs)).then(() => {
      if (gate.isLatest(id)) shown = month;
    });
  };
  // October is requested first but answers last (slow server); September answers first
  await Promise.all([load('october', 40), load('september', 5)]);
  assert.equal(shown, 'september');
});

test('a single request is always current', () => {
  const gate = createLatestGate();
  assert.equal(gate.isLatest(gate.begin()), true);
});
