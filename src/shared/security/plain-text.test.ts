import { test } from "node:test";
import assert from "node:assert/strict";
import { toPlainText } from "./plain-text.js";

test("markup and control characters are removed", () => {
  assert.equal(toPlainText("  <b>Para</b><script>alert(1)</script>cetamol\u0000 "), "Paraalert(1)cetamol");
  assert.equal(toPlainText("5 > 3 < 9"), "5  3  9");
});
