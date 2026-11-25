import { test } from "node:test";
import assert from "node:assert/strict";
import { lagosDate, lagosMonth, monthBounds } from "./lagos.js";

test("a late evening UTC time is already the next day in Lagos", () => {
  assert.equal(lagosDate(new Date("2026-11-24T23:30:00Z")), "2026-11-25");
  assert.equal(lagosDate(new Date("2026-11-24T22:59:00Z")), "2026-11-24");
});

test("the Lagos month follows the Lagos day", () => {
  assert.equal(lagosMonth(new Date("2026-11-30T23:30:00Z")), "2026-12");
  assert.equal(lagosMonth(new Date("2026-11-15T12:00:00Z")), "2026-11");
});

test("month bounds are half open and roll over the year", () => {
  assert.deepEqual(monthBounds("2026-11"), { start: "2026-11-01", end: "2026-12-01" });
  assert.deepEqual(monthBounds("2026-12"), { start: "2026-12-01", end: "2027-01-01" });
  assert.deepEqual(monthBounds("2026-02"), { start: "2026-02-01", end: "2026-03-01" });
});
