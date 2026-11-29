import assert from "node:assert/strict";
import { test } from "node:test";
import { checkSellerDocument, licenceKindFor } from "./account-type-rules.js";

test("a business uploads a Premises Licence, an individual a Practice Licence", () => {
  assert.equal(licenceKindFor("business"), "premises");
  assert.equal(licenceKindFor("individual"), "practice");
});

test("the right licence for the way they operate is allowed", () => {
  assert.equal(checkSellerDocument("business", "premises"), null);
  assert.equal(checkSellerDocument("individual", "practice"), null);
});

test("the other licence is turned away, and says which one to upload", () => {
  const a = checkSellerDocument("business", "practice");
  assert.equal(a?.code, "wrong_document_for_account_type");
  assert.match(a?.message ?? "", /Premises Licence/);
  const b = checkSellerDocument("individual", "premises");
  assert.equal(b?.code, "wrong_document_for_account_type");
  assert.match(b?.message ?? "", /Practice Licence/);
});

test("a CAC certificate is for businesses only", () => {
  assert.equal(checkSellerDocument("business", "cac"), null);
  assert.equal(checkSellerDocument("individual", "cac")?.code, "wrong_document_for_account_type");
});

test("a licence or CAC certificate needs the choice first", () => {
  for (const kind of ["premises", "practice", "cac"] as const) assert.equal(checkSellerDocument(null, kind)?.code, "account_type_required");
});

test("supporting documents are open to everyone", () => {
  for (const t of [null, "business", "individual"] as const) assert.equal(checkSellerDocument(t, "other"), null);
});
