import test from 'node:test';
import assert from 'node:assert/strict';
import { inr, inrSigned, inrCompact, percentChange } from './money.js';

test('rupees use Indian digit grouping', () => {
  assert.equal(inr(1234567.5), '₹12,34,567.50');
  assert.equal(inr(999), '₹999.00');
  assert.equal(inr(100000, 0), '₹1,00,000');
  assert.equal(inr(0), '₹0.00');
  assert.equal(inr(null), '₹0.00');
  assert.equal(inr('abc'), '₹0.00');
});

test('negative amounts carry the minus before the rupee sign', () => {
  assert.equal(inr(-500), '-₹500.00');
  assert.equal(inr(-0.001), '₹0.00'); // rounds to zero: no "-₹0.00"
});

test('signed amounts show direction, but never a sign on zero', () => {
  assert.equal(inrSigned(29250), '+₹29,250.00');
  assert.equal(inrSigned(-580), '-₹580.00');
  assert.equal(inrSigned(0), '₹0.00');
});

test('compact amounts use K, lakh and crore', () => {
  assert.equal(inrCompact(950), '₹950');
  assert.equal(inrCompact(12500), '₹12.5K');
  assert.equal(inrCompact(320000), '₹3.2L');
  assert.equal(inrCompact(14000000), '₹1.4Cr');
  assert.equal(inrCompact(-45000), '-₹45K');
  assert.equal(inrCompact(0), '₹0');
});

test('percent change is blank when there is nothing to compare with', () => {
  assert.equal(percentChange(11.1), '+11.1%');
  assert.equal(percentChange(-4), '-4.0%');
  assert.equal(percentChange(0), '0.0%');
  assert.equal(percentChange(null), '');
  assert.equal(percentChange(undefined), '');
});
