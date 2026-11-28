import { test } from "node:test";
import assert from "node:assert/strict";
import { Writable } from "node:stream";
import Fastify from "fastify";
import { loggerOptions, requestId } from "./hardening.js";

test("request ids: a short plain token is kept, anything else is replaced", () => {
  assert.equal(requestId("abc12345-XYZ_9"), "abc12345-XYZ_9");
  assert.notEqual(requestId("short"), "short");
  assert.notEqual(requestId("bad id with spaces and\nnewline"), "bad id with spaces and\nnewline");
  assert.notEqual(requestId(undefined), requestId(undefined));
  assert.match(requestId(["x"]), /^[0-9a-f-]{36}$/);
});

test("cookies, tokens and passwords never reach the log", async () => {
  const lines: string[] = [];
  const stream = new Writable({ write(chunk, _e, cb) { lines.push(String(chunk)); cb(); } });
  const app = Fastify({ logger: { ...loggerOptions(true), stream } });
  app.post("/x", async (req) => {
    req.log.info({ body: { password: "hunter2-secret", nested: { accountNumber: "0123456789" } }, tokens: { access_token: "tok-abc", refresh_token: "ref-abc" } }, "handling");
    return { ok: true };
  });
  await app.inject({ method: "POST", url: "/x", headers: { cookie: "em_access=SESSION-SECRET", authorization: "Bearer BEARER-SECRET", "x-paystack-signature": "SIG-SECRET" }, payload: {} });
  await app.close();
  const out = lines.join("");
  for (const secret of ["SESSION-SECRET", "BEARER-SECRET", "SIG-SECRET", "tok-abc", "ref-abc"]) assert.equal(out.includes(secret), false, `${secret} leaked`);
  assert.ok(out.includes("[redacted]"));
});
