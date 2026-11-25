import { test } from "node:test";
import assert from "node:assert/strict";
import { isTransferRef, newTransferRef } from "./transfer-ref.js";

test("a transfer reference follows Paystack's rules", () => {
  const ref = newTransferRef(1764000000000);
  assert.match(ref, /^ezw-1764000000000-[a-z]{3}$/);
  assert.ok(ref.length >= 16 && ref.length <= 50);
  assert.equal(ref, ref.toLowerCase());
});

test("only our own transfer references are recognised", () => {
  assert.equal(isTransferRef(newTransferRef()), true);
  assert.equal(isTransferRef("ezm-1764000000000-KQA"), false);
  assert.equal(isTransferRef("something-else"), false);
});
