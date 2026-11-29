import assert from "node:assert/strict";
import { test } from "node:test";

// products/schema.ts reaches the storage helpers, which read the environment when they load. Stand-in values keep this test
// off the network: nothing here talks to Supabase.
process.env.SUPABASE_URL ??= "http://localhost:54321";
process.env.SUPABASE_SERVICE_ROLE_KEY ??= "test-service-role-key-0000000000";
process.env.SUPABASE_ANON_KEY ??= "test-anon-key-000000000000000";
const { createProductBody, updateProductBody } = await import("./schema.js");

test("a new drug needs a cost price, and an edit cannot change stock or prices", () => {
  const base = { name: "Cough Drug", priceKobo: 400000, stock: 38, expiryDate: "2027-12-01", categoryId: "3f1b2c4d-5e6f-4a1b-8c2d-9e0f1a2b3c4d" };
  assert.throws(() => createProductBody.parse(base));
  assert.equal(createProductBody.parse({ ...base, costPriceKobo: 250000 }).costPriceKobo, 250000);
  const edit = updateProductBody.parse({ name: "Cough Syrup", stock: 999, priceKobo: 1, costPriceKobo: 1 });
  assert.deepEqual(edit, { name: "Cough Syrup" });
});
