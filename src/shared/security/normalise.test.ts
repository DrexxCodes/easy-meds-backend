import { test } from "node:test";
import assert from "node:assert/strict";
import { normaliseRegNumber } from "./normalise.js";

test("registration numbers collapse to one canonical form", () => {
  assert.equal(normaliseRegNumber("pcn/12 345-a"), "PCN12345A");
  assert.equal(normaliseRegNumber("PCN12345A"), "PCN12345A");
});
