import assert from "node:assert/strict";
import { test } from "node:test";
import { inventoryExportQuery, inventoryQuery, pricesBody, stockBody } from "./schema.js";

test("the inventory query has sensible defaults and refuses unknown choices", () => {
  const q = inventoryQuery.parse({});
  assert.equal(q.page, 1);
  assert.equal(q.sort, "recent");
  assert.throws(() => inventoryQuery.parse({ level: "plenty" }));
  assert.throws(() => inventoryQuery.parse({ sort: "random" }));
  assert.throws(() => inventoryQuery.parse({ from: "yesterday" }));
  assert.throws(() => inventoryQuery.parse({ category: "not-a-uuid" }));
});

test("the export query takes the same filters and no page", () => {
  const q = inventoryExportQuery.parse({ level: "low", expiry: "soon", from: "2026-11-01", to: "2026-11-30", q: " cough " });
  assert.equal(q.q, "cough");
  assert.equal(q.level, "low");
  assert.equal("page" in q, false);
});

test("a stock change is add or set, with a whole number", () => {
  assert.deepEqual(stockBody.parse({ mode: "add", quantity: 50 }), { mode: "add", quantity: 50 });
  assert.equal(stockBody.parse({ mode: "add", quantity: -5, note: "Damaged <b>in</b> storage" }).note, "Damaged in storage");
  assert.equal(stockBody.parse({ mode: "set", quantity: 0 }).quantity, 0);
  assert.throws(() => stockBody.parse({ mode: "swap", quantity: 1 }));
  assert.throws(() => stockBody.parse({ mode: "add", quantity: 1.5 }));
  assert.throws(() => stockBody.parse({ mode: "add", quantity: "5" }));
  assert.throws(() => stockBody.parse({ mode: "add", quantity: 1, note: "x".repeat(201) }));
});

test("a price change needs at least one price, in kobo", () => {
  assert.deepEqual(pricesBody.parse({ priceKobo: 150000 }), { priceKobo: 150000 });
  assert.deepEqual(pricesBody.parse({ costKobo: 90000 }), { costKobo: 90000 });
  assert.throws(() => pricesBody.parse({}));
  assert.throws(() => pricesBody.parse({ note: "only a note" }));
  assert.throws(() => pricesBody.parse({ priceKobo: 99 }));
  assert.throws(() => pricesBody.parse({ costKobo: 0 }));
});
