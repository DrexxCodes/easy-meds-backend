import { test } from "node:test";
import assert from "node:assert/strict";
import { bpsOf, feeKobo } from "./index.js";

test("bpsOf rounds to whole kobo", () => {
  assert.equal(bpsOf(100_000, 250), 2_500);
  assert.equal(bpsOf(333, 250), 8);
});

test("feeKobo adds percentage and flat parts", () => {
  assert.equal(feeKobo(1_000_000, 150, 5_000), 20_000);
});
