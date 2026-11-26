import type { FastifyInstance } from "fastify";
import { auth, authenticate, requireAdmin, requireRole } from "../../shared/guards/auth.js";
import { pageQuery, uuidParam } from "../../shared/validation/parse.js";
import { createTierBody, reverseBody, updateTierBody } from "./schema.js";
import { adminOverview, createTier, myBalance, myHistory, myTiers, reverseCoins, updateTier } from "./service.js";

// Buyers read their own coins. Spending them happens inside POST /checkout, never here.
export async function loyaltyRoutes(app: FastifyInstance) {
  const buyer = { preHandler: [authenticate, requireRole("customer")] };

  app.get("/loyalty/balance", buyer, async (req) => myBalance(auth(req).userId));
  app.get("/loyalty/tiers", buyer, async (req) => myTiers(auth(req).userId));
  app.get("/loyalty/history", buyer, async (req) => {
    const q = pageQuery.parse(req.query);
    return myHistory(auth(req).userId, q.page, q.pageSize);
  });
}

// Super admin edits tiers. Finance can look. Reversing coins after a refund is finance and super admin.
export async function loyaltyAdminRoutes(app: FastifyInstance) {
  app.get("/admin/loyalty", { preHandler: [authenticate, requireAdmin("settings.view")] }, () => adminOverview());

  app.post("/admin/loyalty/tiers", { preHandler: [authenticate, requireAdmin("settings.edit")] }, async (req, reply) =>
    reply.status(201).send(await createTier(auth(req).userId, createTierBody.parse(req.body))),
  );

  app.patch("/admin/loyalty/tiers/:id", { preHandler: [authenticate, requireAdmin("settings.edit")] }, async (req) => {
    await updateTier(auth(req).userId, uuidParam.parse(req.params).id, updateTierBody.parse(req.body));
    return { ok: true };
  });

  app.post("/admin/loyalty/reversals", { preHandler: [authenticate, requireAdmin("loyalty.reverse")] }, async (req) =>
    reverseCoins(auth(req).userId, reverseBody.parse(req.body)),
  );
}
