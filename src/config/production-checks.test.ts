import { test } from "node:test";
import assert from "node:assert/strict";
import { productionProblems } from "./production-checks.js";

const good = { NODE_ENV: "production", PAYSTACK_SECRET_KEY: "sk_live_abcdef", WEB_ORIGIN: "https://easymeds.ng", COOKIE_DOMAIN: ".easymeds.ng", PAYSTACK_BASE_URL: "https://api.paystack.co", RUN_JOBS: true };

test("a correct production setup has no problems, and development is never checked", () => {
  assert.deepEqual(productionProblems(good), []);
  assert.deepEqual(productionProblems({ NODE_ENV: "development", WEB_ORIGIN: "http://localhost:3000", PAYSTACK_BASE_URL: "http://localhost:4100", RUN_JOBS: true }), []);
});

test("each unsafe production setting is named", () => {
  assert.equal(productionProblems({ ...good, PAYSTACK_SECRET_KEY: undefined }).length, 1);
  assert.match(productionProblems({ ...good, PAYSTACK_SECRET_KEY: "sk_test_x" })[0] ?? "", /test key/);
  assert.match(productionProblems({ ...good, WEB_ORIGIN: "http://easymeds.ng" })[0] ?? "", /https/);
  assert.ok(productionProblems({ ...good, WEB_ORIGIN: "https://localhost:3000" }).some((p) => /localhost/.test(p)));
  assert.match(productionProblems({ ...good, COOKIE_DOMAIN: undefined })[0] ?? "", /COOKIE_DOMAIN/);
  assert.match(productionProblems({ ...good, PAYSTACK_BASE_URL: "http://localhost:4100" })[0] ?? "", /fake Paystack/);
});
