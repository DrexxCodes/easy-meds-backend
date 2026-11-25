import type { FastifyInstance } from "fastify";
import { auth, authenticate, requireRole } from "../../shared/guards/auth.js";
import { pageQuery, uuidParam } from "../../shared/validation/parse.js";
import { buyerOrder, buyerOrders, moveOrder, statusBody, wholesalerOrder, wholesalerOrders } from "./service.js";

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
  app.get("/wholesaler/orders/:id", seller, async (req) => wholesalerOrder(auth(req).userId, uuidParam.parse(req.params).id));

  app.patch("/wholesaler/orders/:id/status", seller, async (req) => {
    await moveOrder(auth(req).userId, uuidParam.parse(req.params).id, statusBody.parse(req.body).status);
    return { ok: true };
  });
}
