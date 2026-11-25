import type { FastifyInstance } from "fastify";
import { auth, authenticate, requireRole, requireVerified } from "../../shared/guards/auth.js";
import { uuidParam } from "../../shared/validation/parse.js";
import { resolveBody, saveBody } from "./schema.js";
import { banks, list, remove, resolve, save } from "./service.js";

export async function bankAccountRoutes(app: FastifyInstance) {
  const seller = { preHandler: [authenticate, requireRole("wholesaler")] };
  const verifiedSeller = { preHandler: [authenticate, requireRole("wholesaler"), requireVerified] };
  // Each resolve and save costs a Paystack call, so they are limited harder than the rest of the API.
  const tight = { rateLimit: { max: 20, timeWindow: "1 minute" } };

  // The list barely changes, so browsers may keep it for an hour.
  app.get("/banks", seller, async (_req, reply) => {
    reply.header("cache-control", "private, max-age=3600");
    return banks();
  });

  app.post("/bank-accounts/resolve", { ...verifiedSeller, config: tight }, async (req) => {
    const b = resolveBody.parse(req.body);
    return resolve(b.bankCode, b.accountNumber);
  });

  app.get("/bank-accounts", seller, async (req) => list(auth(req).userId));

  app.post("/bank-accounts", { ...verifiedSeller, config: tight }, async (req, reply) => {
    const b = saveBody.parse(req.body);
    return reply.status(201).send(await save(auth(req).userId, b.bankCode, b.accountNumber));
  });

  app.delete("/bank-accounts/:id", seller, async (req) => {
    await remove(auth(req).userId, uuidParam.parse(req.params).id);
    return { ok: true };
  });
}
