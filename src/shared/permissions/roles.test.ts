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
