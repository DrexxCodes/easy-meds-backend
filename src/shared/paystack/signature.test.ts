import { test } from "node:test";
import assert from "node:assert/strict";
import { createHmac } from "node:crypto";
import { isValidSignature } from "./signature.js";

const body = '{"event":"charge.success","data":{"reference":"ezm-1-ABC"}}';
const sign = (b: string, s: string) => createHmac("sha512", s).update(b).digest("hex");

test("accepts a correct signature and rejects wrong, missing or tampered ones", () => {
  assert.equal(isValidSignature(body, sign(body, "sk"), "sk"), true);
  assert.equal(isValidSignature(body, sign(body, "other"), "sk"), false);
  assert.equal(isValidSignature(body + " ", sign(body, "sk"), "sk"), false);
  assert.equal(isValidSignature(body, undefined, "sk"), false);
  assert.equal(isValidSignature(body, "short", "sk"), false);
});
