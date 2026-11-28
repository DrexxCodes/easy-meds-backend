import { test } from "node:test";
import assert from "node:assert/strict";
import { isDue, reconcileWindow } from "./rollup-window.js";

test("the window starts at the first of the month, or yesterday when that is earlier", () => {
  assert.deepEqual(reconcileWindow("2026-11-27"), { from: "2026-11-01", to: "2026-11-27" });
  assert.deepEqual(reconcileWindow("2026-12-01"), { from: "2026-11-30", to: "2026-12-01" });
  assert.deepEqual(reconcileWindow("2027-01-01"), { from: "2026-12-31", to: "2027-01-01" });
});

test("it is due after 02:00 Lagos once a day", () => {
  assert.equal(isDue(new Date("2026-11-27T00:30:00Z"), null), false); // 01:30 Lagos
  assert.equal(isDue(new Date("2026-11-27T01:00:00Z"), null), true); // 02:00 Lagos
  assert.equal(isDue(new Date("2026-11-27T09:00:00Z"), "2026-11-27"), false);
  assert.equal(isDue(new Date("2026-11-27T09:00:00Z"), "2026-11-26"), true);
  assert.equal(isDue(new Date("2026-11-27T23:30:00Z"), "2026-11-27"), false); // 00:30 Lagos on the 28th: a new day, but not yet 02:00
  assert.equal(isDue(new Date("2026-11-28T01:00:00Z"), "2026-11-27"), true); // 02:00 Lagos on the 28th
});
