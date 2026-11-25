import { test } from "node:test";
import assert from "node:assert/strict";
import { priceCart } from "./pricing.js";

const rates = { buyerFeeBps: 150, buyerFeeFlatKobo: 10_000, deliveryFeeKobo: 150_000 };

test("one wholesaler: fee on subtotal, one delivery fee", () => {
  const p = priceCart([{ wholesalerId: "a", unitPriceKobo: 1_000_000, quantity: 2 }], rates);
  assert.equal(p.subtotalKobo, 2_000_000);
  assert.equal(p.buyerFeeKobo, 40_000); // 1.5% of 2,000,000 plus 10,000
  assert.equal(p.deliveryKobo, 150_000);
  assert.equal(p.totalKobo, 2_190_000);
});

test("two wholesalers: two orders, two delivery fees, each credited its own subtotal", () => {
  const p = priceCart(
    [
      { wholesalerId: "a", unitPriceKobo: 500_000, quantity: 1 },
      { wholesalerId: "b", unitPriceKobo: 300_000, quantity: 3 },
      { wholesalerId: "a", unitPriceKobo: 100_000, quantity: 1 },
    ],
    rates,
  );
  assert.deepEqual(p.orders.map((o) => [o.wholesalerId, o.subtotalKobo]), [["a", 600_000], ["b", 900_000]]);
  assert.equal(p.deliveryKobo, 300_000);
});

test("discount lowers what the buyer pays but not what wholesalers are credited", () => {
  const p = priceCart([{ wholesalerId: "a", unitPriceKobo: 1_000_000, quantity: 1 }], { ...rates, deliveryFeeKobo: 0 }, 30_000);
  assert.equal(p.orders[0]!.subtotalKobo, 1_000_000);
  assert.equal(p.totalKobo, 1_000_000 - 30_000 + p.buyerFeeKobo);
});
