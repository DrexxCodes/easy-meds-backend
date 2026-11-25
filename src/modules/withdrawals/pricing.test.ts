import { test } from "node:test";
import assert from "node:assert/strict";
import { priceWithdrawal } from "./pricing.js";

const rates = { withdrawalFeeBps: 100, withdrawalFeeFlatKobo: 5000 };

test("fee is a percentage plus a flat amount, taken from the day's total", () => {
  assert.deepEqual(priceWithdrawal(200_000, rates), { grossKobo: 200_000, feeKobo: 7_000, netKobo: 193_000, minNetKobo: 10_000, tooSmall: false });
});

test("a zero fee setting sends everything", () => {
  assert.equal(priceWithdrawal(50_000, { withdrawalFeeBps: 0, withdrawalFeeFlatKobo: 0 }).netKobo, 50_000);
});

test("half a kobo rounds up, like round() in the SQL function", () => {
  assert.equal(priceWithdrawal(1, { withdrawalFeeBps: 5000, withdrawalFeeFlatKobo: 0 }).feeKobo, 1);
  assert.equal(priceWithdrawal(3, { withdrawalFeeBps: 5000, withdrawalFeeFlatKobo: 0 }).feeKobo, 2);
  assert.equal(priceWithdrawal(149, { withdrawalFeeBps: 100, withdrawalFeeFlatKobo: 0 }).feeKobo, 1);
});

test("a day too small to cover the fee, or the minimum, is flagged", () => {
  assert.equal(priceWithdrawal(5_000, rates).tooSmall, true); // fee equals the amount
  assert.equal(priceWithdrawal(12_000, rates).tooSmall, true); // 12000 - 5120 = 6880, below the 10000 minimum
  assert.equal(priceWithdrawal(16_000, rates).tooSmall, false);
});

test("nothing to withdraw has no fee", () => {
  const p = priceWithdrawal(0, rates);
  assert.equal(p.feeKobo, 0);
  assert.equal(p.tooSmall, true);
});
