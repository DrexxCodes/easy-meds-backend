import { test } from "node:test";
import assert from "node:assert/strict";
import { allowedMoves, needsNote } from "./rules.js";

test("an open report can be picked up or closed, a reviewing one can only be closed", () => {
  assert.deepEqual(allowedMoves("open", "support"), ["reviewing", "resolved", "dismissed"]);
  assert.deepEqual(allowedMoves("reviewing", "support"), ["resolved", "dismissed"]);
});

test("only the super admin can reopen a closed report", () => {
  assert.deepEqual(allowedMoves("resolved", "super_admin"), ["reviewing"]);
  assert.deepEqual(allowedMoves("dismissed", "super_admin"), ["reviewing"]);
  assert.deepEqual(allowedMoves("resolved", "support"), []);
  assert.deepEqual(allowedMoves("dismissed", null), []);
});

test("closing needs a note", () => {
  assert.equal(needsNote("resolved"), true);
  assert.equal(needsNote("dismissed"), true);
  assert.equal(needsNote("reviewing"), false);
});
