import assert from "node:assert/strict";
import { test } from "node:test";
import { AppError } from "../errors/app-error.js";
import { DbError, appCode, appDetail, isUniqueViolation, likeEscape, mapAppCode, toIso, unwrap, violatedConstraint } from "./errors.js";

test("unwrap returns data and throws a DbError on failure", () => {
  assert.equal(unwrap({ data: 5, error: null }), 5);
  assert.throws(() => unwrap({ data: null, error: { message: "boom", code: "XX000" } }), (e) => e instanceof DbError && e.code === "XX000");
});

test("unique violations expose the constraint name", () => {
  const e = new DbError({ code: "23505", message: 'duplicate key value violates unique constraint "users_email_key"' });
  assert.equal(isUniqueViolation(e), true);
  assert.equal(violatedConstraint(e), "users_email_key");
  assert.equal(isUniqueViolation(new Error("x")), false);
});

test("application codes come from P0001 only", () => {
  assert.equal(appCode(new DbError({ code: "P0001", message: "cart_empty" })), "cart_empty");
  assert.equal(appCode(new DbError({ code: "23505", message: "cart_empty" })), undefined);
  assert.deepEqual(appDetail(new DbError({ code: "P0001", message: "cart_invalid", details: '{"issues":[1]}' })), { issues: [1] });
  assert.equal(appDetail(new DbError({ code: "P0001", message: "x", details: "" })), undefined);
  assert.equal(appDetail(new DbError({ code: "P0001", message: "x", details: "not json" })), undefined);
});

test("mapAppCode maps known codes and rethrows the rest", () => {
  const known = new DbError({ code: "P0001", message: "not_found" });
  assert.throws(() => mapAppCode(known, { not_found: () => new AppError(404, "not_found", "Gone") }), (e) => e instanceof AppError && e.statusCode === 404);
  const unknown = new DbError({ code: "P0001", message: "weird" });
  assert.throws(() => mapAppCode(unknown, {}), (e) => e === unknown);
});

test("likeEscape neutralises wildcards", () => {
  assert.equal(likeEscape("50%_off\\"), "50\\%\\_off\\\\");
});

test("toIso normalises the timestamp style PostgREST returns", () => {
  assert.equal(toIso("2026-11-24T12:00:00.123456+00:00"), "2026-11-24T12:00:00.123Z");
});
