import assert from "node:assert/strict";
import { test } from "node:test";
import cors from "@fastify/cors";
import Fastify from "fastify";
import { corsOptions } from "./cors.js";

async function preflight(origin: string, method: string) {
  const app = Fastify();
  await app.register(cors, corsOptions("http://localhost:3000"));
  app.patch("/wholesaler/store", async () => ({ ok: true }));
  const res = await app.inject({
    method: "OPTIONS",
    url: "/wholesaler/store",
    headers: { origin, "access-control-request-method": method, "access-control-request-headers": "content-type" },
  });
  await app.close();
  return res;
}

test("preflight allows PATCH, PUT and DELETE from the web app", async () => {
  for (const method of ["PATCH", "PUT", "DELETE"]) {
    const res = await preflight("http://localhost:3000", method);
    assert.equal(res.statusCode, 204);
    assert.match(String(res.headers["access-control-allow-methods"]), new RegExp(method));
    assert.equal(res.headers["access-control-allow-credentials"], "true");
  }
});

test("store subdomains are allowed and other origins are not", async () => {
  const sub = await preflight("http://drug-dude.localhost:3000", "PATCH");
  assert.equal(sub.headers["access-control-allow-origin"], "http://drug-dude.localhost:3000");
  const other = await preflight("http://evil.example", "PATCH");
  assert.equal(other.headers["access-control-allow-origin"], undefined);
});
