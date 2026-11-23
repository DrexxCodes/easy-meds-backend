import { test } from "node:test";
import assert from "node:assert/strict";
import { newPaymentRef } from "./payment-ref.js";

test("payment ref matches ezm-{ms}-{3 letters}", () => {
  assert.match(newPaymentRef(1764000000000), /^ezm-1764000000000-[A-Z]{3}$/);
});
