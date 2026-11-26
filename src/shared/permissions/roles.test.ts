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
