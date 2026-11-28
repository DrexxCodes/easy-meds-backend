import { test } from "node:test";
import assert from "node:assert/strict";
import { coinsEarned, discountFor, freeDeliveryFor, marginSamples, offerTiers, paystackFeeKobo } from "./rules.js";

test("discount is a percentage of the whole subtotal", () => {
  assert.equal(discountFor(300_000, 500), 15_000);
  assert.equal(discountFor(1_000_000, 1000), 100_000);
  assert.equal(discountFor(333, 500), 17); // 16.65 rounds to the nearest kobo
});

// These cases are copied from supabase/tests/loyalty.test.sql so the two implementations cannot drift apart.
test("coins earn on eligible items only", () => {
  assert.equal(coinsEarned({ eligibleKobo: 200_000, subtotalKobo: 300_000, discountKobo: 0, coinsPerNaira: 1 }), 2000);
  assert.equal(coinsEarned({ eligibleKobo: 0, subtotalKobo: 300_000, discountKobo: 0, coinsPerNaira: 1 }), 0);
});

test("the discount comes off the eligible part in proportion before coins are earned", () => {
  // 15,000 off a 300,000 cart. The eligible 200,000 loses 10,000, so cash is 190,000 naira-kobo = 1,900 naira.
  assert.equal(coinsEarned({ eligibleKobo: 200_000, subtotalKobo: 300_000, discountKobo: 15_000, coinsPerNaira: 1 }), 1900);
  assert.equal(coinsEarned({ eligibleKobo: 300_000, subtotalKobo: 300_000, discountKobo: 15_000, coinsPerNaira: 1 }), 2850);
});

test("fractional rates round down and stay exact", () => {
  assert.equal(coinsEarned({ eligibleKobo: 100_000, subtotalKobo: 100_000, discountKobo: 0, coinsPerNaira: 0.5 }), 500);
  assert.equal(coinsEarned({ eligibleKobo: 99_900, subtotalKobo: 99_900, discountKobo: 0, coinsPerNaira: 0.5 }), 499); // 999 naira * 0.5 = 499.5
  assert.equal(coinsEarned({ eligibleKobo: 100_000, subtotalKobo: 100_000, discountKobo: 0, coinsPerNaira: 0.0001 }), 0);
  assert.equal(coinsEarned({ eligibleKobo: 100_000, subtotalKobo: 100_000, discountKobo: 0, coinsPerNaira: 0 }), 0);
  // A 4 decimal rate on a large cart is where floating point would slip.
  assert.equal(coinsEarned({ eligibleKobo: 9_999_999_900, subtotalKobo: 9_999_999_900, discountKobo: 0, coinsPerNaira: 0.0003 }), 29_999);
});

test("tiers are offered cheapest first with what the buyer is short", () => {
  const tiers = [
    { id: "b", percentBps: 1000, coinsRequired: 5000, active: true },
    { id: "a", percentBps: 500, coinsRequired: 1000, active: true },
    { id: "off", percentBps: 2000, coinsRequired: 9000, active: false },
  ];
  const offers = offerTiers(tiers, 2000, 300_000);
  assert.deepEqual(offers.map((o) => o.id), ["a", "b"]);
  assert.deepEqual(offers.map((o) => [o.affordable, o.coinsShort, o.discountKobo, o.selectable]), [[true, 0, 15_000, true], [false, 3000, 30_000, false]]);
});

test("a tier that would take nothing off a tiny cart cannot be chosen", () => {
  const [offer] = offerTiers([{ id: "a", percentBps: 1, coinsRequired: 10, active: true }], 100, 100);
  assert.equal(offer!.discountKobo, 0);
  assert.equal(offer!.affordable, true);
  assert.equal(offer!.selectable, false);
});

test("Paystack fee: percentage plus flat from 2,500 naira, capped", () => {
  assert.equal(paystackFeeKobo(100_000), 1_500); // under 2,500 naira: no flat part
  assert.equal(paystackFeeKobo(500_000), 17_500); // 1.5% of 5,000 naira plus 100 naira
  assert.equal(paystackFeeKobo(900_000_000), 200_000); // capped at 2,000 naira
});

test("margin goes negative when the discount outgrows the buyer fee", () => {
  const rates = { buyerFeeBps: 300, buyerFeeFlatKobo: 0, deliveryFeeKobo: 0 };
  const small = marginSamples(rates, 100, [5_000_000]); // 1% off against a 3% fee: 150,000 - 86,500 Paystack - 50,000
  assert.ok(small[0]!.marginKobo > 0);
  const big = marginSamples(rates, 500, [5_000_000]); // 5% off against a 3% fee
  assert.ok(big[0]!.marginKobo < 0);
});

test("a flat Paystack fee can make a small cart lose money even with a small discount", () => {
  const rates = { buyerFeeBps: 300, buyerFeeFlatKobo: 0, deliveryFeeKobo: 0 };
  assert.ok(marginSamples(rates, 100, [500_000])[0]!.marginKobo < 0);
});

// These cases mirror supabase/tests/freedelivery.test.sql.
test("free delivery: holding at least the threshold unlocks it, one coin short does not", () => {
  assert.deepEqual(freeDeliveryFor(500, 600), { thresholdCoins: 500, unlocked: true, coinsShort: 0 });
  assert.deepEqual(freeDeliveryFor(500, 500), { thresholdCoins: 500, unlocked: true, coinsShort: 0 });
  assert.deepEqual(freeDeliveryFor(500, 499), { thresholdCoins: 500, unlocked: false, coinsShort: 1 });
  assert.deepEqual(freeDeliveryFor(500, 0), { thresholdCoins: 500, unlocked: false, coinsShort: 500 });
});

test("free delivery: off when there is no threshold, whatever the buyer holds", () => {
  assert.deepEqual(freeDeliveryFor(null, 1_000_000), { thresholdCoins: null, unlocked: false, coinsShort: 0 });
});

test("free delivery: coins spent on a tier come off first", () => {
  assert.equal(freeDeliveryFor(500, 1300, 1100).unlocked, false); // 200 left
  assert.equal(freeDeliveryFor(500, 1000, 400).unlocked, true); // 600 left
  assert.equal(freeDeliveryFor(500, 1000, 500).unlocked, true); // exactly 500 left
  assert.equal(freeDeliveryFor(500, 1000, 501).unlocked, false);
  assert.equal(freeDeliveryFor(500, 1000, 501).coinsShort, 1);
});

test("tiers that would cost the buyer their free delivery are flagged", () => {
  const tiers = [
    { id: "big", percentBps: 500, coinsRequired: 1100, active: true },
    { id: "small", percentBps: 300, coinsRequired: 400, active: true },
  ];
  const offers = offerTiers(tiers, 1300, 100_000, 500);
  assert.deepEqual(offers.map((o) => [o.id, o.costsFreeDelivery]), [["small", false], ["big", true]]);
  // Not riding free to begin with, so a tier costs nothing extra.
  assert.deepEqual(offerTiers(tiers, 450, 100_000, 500).map((o) => o.costsFreeDelivery), [false, false]);
  // Feature off.
  assert.deepEqual(offerTiers(tiers, 1300, 100_000, null).map((o) => o.costsFreeDelivery), [false, false]);
  assert.deepEqual(offerTiers(tiers, 1300, 100_000).map((o) => o.costsFreeDelivery), [false, false]);
});
