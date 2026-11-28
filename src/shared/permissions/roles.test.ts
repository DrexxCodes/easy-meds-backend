import { test } from "node:test";
import assert from "node:assert/strict";
import { adminCan } from "./roles.js";

test("only super admin can edit settings or change account status", () => {
  assert.equal(adminCan("super_admin", "settings.edit"), true);
  assert.equal(adminCan("finance", "settings.edit"), false);
  assert.equal(adminCan("support", "users.status"), false);
  assert.equal(adminCan("verifier", "verification.review"), true);
  assert.equal(adminCan(null, "users.view"), false);
});

test("only super admin and finance can see withdrawals", () => {
  assert.equal(adminCan("super_admin", "withdrawals.view"), true);
  assert.equal(adminCan("finance", "withdrawals.view"), true);
  assert.equal(adminCan("support", "withdrawals.view"), false);
  assert.equal(adminCan("verifier", "withdrawals.view"), false);
});

test("only super admin and finance can reverse coins after a refund", () => {
  assert.equal(adminCan("super_admin", "loyalty.reverse"), true);
  assert.equal(adminCan("finance", "loyalty.reverse"), true);
  assert.equal(adminCan("support", "loyalty.reverse"), false);
  assert.equal(adminCan("verifier", "loyalty.reverse"), false);
});

test("analytics are for super admin and finance, reports are worked by super admin and support", () => {
  assert.equal(adminCan("super_admin", "analytics.view"), true);
  assert.equal(adminCan("finance", "analytics.view"), true);
  assert.equal(adminCan("support", "analytics.view"), false);
  assert.equal(adminCan("verifier", "analytics.view"), false);
  for (const p of ["reports.view", "reports.manage"] as const) {
    assert.equal(adminCan("super_admin", p), true);
    assert.equal(adminCan("support", p), true);
    assert.equal(adminCan("finance", p), false);
    assert.equal(adminCan("verifier", p), false);
  }
});
