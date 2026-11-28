import { test } from "node:test";
import assert from "node:assert/strict";
import { addDays, addMonths, daysBetween, lagosHour, monthStart } from "../../shared/time/lagos.js";
import { camelPoint, compare, pick, totals, windowFor, WHOLESALER_METRICS } from "./ranges.js";

test("calendar helpers cross month and year ends", () => {
  assert.equal(addDays("2026-03-01", -1), "2026-02-28");
  assert.equal(addDays("2028-02-28", 1), "2028-02-29");
  assert.equal(addDays("2026-12-31", 1), "2027-01-01");
  assert.equal(monthStart("2026-11-27"), "2026-11-01");
  assert.equal(addMonths("2026-11-27", 1), "2026-12-01");
  assert.equal(addMonths("2026-01-15", -1), "2025-12-01");
  assert.equal(addMonths("2026-01-15", -13), "2024-12-01");
  assert.equal(daysBetween("2026-11-01", "2026-11-27"), 26);
});

test("lagos hour is UTC plus one", () => {
  assert.equal(lagosHour(new Date("2026-11-27T01:30:00Z")), 2);
  assert.equal(lagosHour(new Date("2026-11-27T23:30:00Z")), 0);
});

test("a 7 day window includes today and the previous window is the 7 days before", () => {
  const { current, previous } = windowFor("7d", "2026-11-27");
  assert.deepEqual(current, { grain: "day", from: "2026-11-21", to: "2026-11-27" });
  assert.deepEqual(previous, { grain: "day", from: "2026-11-14", to: "2026-11-20" });
  assert.equal(daysBetween(current.from, current.to), daysBetween(previous.from, previous.to));
});

test("a 6 month window is whole months ending with this one", () => {
  const { current, previous } = windowFor("6m", "2026-11-27");
  assert.deepEqual(current, { grain: "month", from: "2026-06-01", to: "2026-11-01" });
  assert.deepEqual(previous, { grain: "month", from: "2025-12-01", to: "2026-05-01" });
  assert.equal(windowFor("12m", "2026-01-05").current.from, "2025-02-01");
});

test("totals add every metric and ignore the period", () => {
  assert.deepEqual(totals([{ period: "a", orders: 1, salesKobo: 100 }, { period: "b", orders: 2, salesKobo: 50 }]), { orders: 3, salesKobo: 150 });
});

test("compare reports the percentage change and null when there was nothing before", () => {
  const c = compare({ orders: 12, salesKobo: 0, newMetric: 5 }, { orders: 10, salesKobo: 400, newMetric: 0 });
  assert.deepEqual(c.orders, { current: 12, previous: 10, change: 20 });
  assert.equal(c.salesKobo?.change, -100);
  assert.equal(c.newMetric?.change, null);
});

test("points are camelCased, and a wholesaler only gets seller metrics", () => {
  const p = camelPoint({ period: "2026-11-01", sales_kobo: 5, buyer_fees_kobo: 9, drugs_uploaded: 2, withdrawn_kobo: 1, orders: 1, accrued_kobo: 5 });
  assert.equal(p.salesKobo, 5);
  assert.deepEqual(pick(p, WHOLESALER_METRICS), { period: "2026-11-01", salesKobo: 5, drugsUploaded: 2, withdrawnKobo: 1, orders: 1, accruedKobo: 5 });
});
