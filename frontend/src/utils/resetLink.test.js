import test from 'node:test';
import assert from 'node:assert/strict';
import { parseResetToken } from './resetLink.js';

test('reads the secret from the address fragment', () => {
  assert.equal(parseResetToken('#reset=abc-DEF_123'), 'abc-DEF_123');
  assert.equal(parseResetToken('#foo=1&reset=xyz'), 'xyz');
});

test('decodes escaped characters and survives bad escapes', () => {
  assert.equal(parseResetToken('#reset=a%2Fb'), 'a/b');
  assert.equal(parseResetToken('#reset=100%'), '100%');
});

test('nothing to read when the address has no reset link', () => {
  assert.equal(parseResetToken(''), null);
  assert.equal(parseResetToken(undefined), null);
  assert.equal(parseResetToken('#other=1'), null);
});
