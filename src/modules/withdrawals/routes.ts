import type { FastifyInstance } from "fastify";
import { auth, authenticate, requireAdmin, requireRole, requireVerified } from "../../shared/guards/auth.js";
import { pageQuery, uuidParam } from "../../shared/validation/parse.js";
import { adminListQuery, withdrawBody } from "./schema.js";
import { adminDetail, adminList, adminRecheck, myWithdrawal, myWithdrawals, requestWithdrawal } from "./service.js";

export async function withdrawalRoutes(app: FastifyInstance) {
  const seller = { preHandler: [authenticate, requireRole("wholesaler")] };

  app.get("/withdrawals", seller, async (req) => {
    const q = pageQuery.parse(req.query);
    return myWithdrawals(auth(req).userId, q.page, q.pageSize);
  });
  app.get("/withdrawals/:id", seller, async (req) => myWithdrawal(auth(req).userId, uuidParam.parse(req.params).id));

  app.post(
    "/withdrawals",
    { preHandler: [authenticate, requireRole("wholesaler"), requireVerified], config: { rateLimit: { max: 6, timeWindow: "1 minute" } } },
    async (req, reply) => reply.status(201).send(await requestWithdrawal(auth(req).userId, withdrawBody.parse(req.body), req.log)),
  );
}

// Finance and super admin. Reading is free. The only action is asking Paystack again about a stuck transfer.
export async function withdrawalAdminRoutes(app: FastifyInstance) {
  const guard = { preHandler: [authenticate, requireAdmin("withdrawals.view")] };

  app.get("/admin/withdrawals", guard, async (req) => {
    const q = pageQuery.extend(adminListQuery.shape).parse(req.query);
    return adminList({ q: q.q, status: q.status }, q.page, q.pageSize);
  });
  app.get("/admin/withdrawals/:id", guard, async (req) => adminDetail(uuidParam.parse(req.params).id));
  app.post("/admin/withdrawals/:id/recheck", guard, async (req) => adminRecheck(auth(req).userId, uuidParam.parse(req.params).id, req.log));
}

