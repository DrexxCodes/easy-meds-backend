import type { FastifyInstance } from "fastify";
import { auth, authenticate, requireRole } from "../../shared/guards/auth.js";
import { dayParam, monthQuery } from "./schema.js";
import { walletDay, walletDays, walletSummary } from "./service.js";

// Read only. Every query is scoped to the signed in wholesaler. A suspended wholesaler can still look at their wallet.
export async function walletRoutes(app: FastifyInstance) {
  const seller = { preHandler: [authenticate, requireRole("wholesaler")] };

  app.get("/wallet/summary", seller, async (req) => walletSummary(auth(req).userId));
  app.get("/wallet/days", seller, async (req) => walletDays(auth(req).userId, monthQuery.parse(req.query).month));
  app.get("/wallet/days/:day", seller, async (req) => {
    const a = auth(req);
    return walletDay(a.userId, a.status, dayParam.parse(req.params).day);
  });
}
