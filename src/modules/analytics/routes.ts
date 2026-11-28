import type { FastifyInstance } from "fastify";
import { auth, authenticate, requireAdmin, requireRole } from "../../shared/guards/auth.js";
import { rangeQuery } from "./schema.js";
import { platformAnalytics, wholesalerAnalytics } from "./service.js";

export async function analyticsRoutes(app: FastifyInstance) {
  app.get("/wholesaler/analytics", { preHandler: [authenticate, requireRole("wholesaler")] }, async (req) =>
    wholesalerAnalytics(auth(req).userId, rangeQuery.parse(req.query).range),
  );
  app.get("/admin/analytics", { preHandler: [authenticate, requireAdmin("analytics.view")] }, async (req) =>
    platformAnalytics(rangeQuery.parse(req.query).range),
  );
}
