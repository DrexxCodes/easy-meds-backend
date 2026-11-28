import type { FastifyInstance } from "fastify";
import { auth, authenticate, requireAdmin, requireRole } from "../../shared/guards/auth.js";
import { pageQuery, uuidParam } from "../../shared/validation/parse.js";
import { adminOrder, buyerOrder, buyerOrders, moveOrder, orderCounts, statusBody, wholesalerOrder, wholesalerOrders } from "./service.js";

export async function orderRoutes(app: FastifyInstance) {
  const buyer = { preHandler: [authenticate, requireRole("customer")] };
  const seller = { preHandler: [authenticate, requireRole("wholesaler")] };

  app.get("/orders", buyer, async (req) => {
    const q = pageQuery.parse(req.query);
    return buyerOrders(auth(req).userId, q.page, q.pageSize);
  });
  app.get("/orders/:id", buyer, async (req) => buyerOrder(auth(req).userId, uuidParam.parse(req.params).id));

  app.get("/wholesaler/orders", seller, async (req) => {
    const q = pageQuery.parse(req.query);
    return wholesalerOrders(auth(req).userId, q.page, q.pageSize);
  });
  // The badge in the seller's menu. Light on purpose: one indexed count, none of the dashboard.
  app.get("/wholesaler/order-counts", seller, async (req) => orderCounts(auth(req).userId));
  app.get("/wholesaler/orders/:id", seller, async (req) => wholesalerOrder(auth(req).userId, uuidParam.parse(req.params).id));

  // Read only. Payments are where admins find orders, so the same permission opens them.
  app.get("/admin/orders/:id", { preHandler: [authenticate, requireAdmin("payments.view")] }, async (req) => adminOrder(uuidParam.parse(req.params).id));

  app.patch("/wholesaler/orders/:id/status", seller, async (req) => {
    await moveOrder(auth(req).userId, uuidParam.parse(req.params).id, statusBody.parse(req.body).status);
    return { ok: true };
  });
}
