import type { FastifyInstance } from "fastify";
import { auth, authenticate, requireRole, requireVerified } from "../../shared/guards/auth.js";
import { setItemBody } from "./schema.js";
import { emptyCart, getCart, setItem } from "./service.js";

export async function cartRoutes(app: FastifyInstance) {
  // Unverified buyers can browse but cannot add to a cart or check out.
  const read = { preHandler: [authenticate, requireRole("customer")] };
  const write = { preHandler: [authenticate, requireRole("customer"), requireVerified] };

  app.get("/cart", read, async (req) => getCart(auth(req).userId));

  app.put("/cart/items", write, async (req) => {
    const { productId, quantity } = setItemBody.parse(req.body);
    await setItem(auth(req).userId, productId, quantity);
    return getCart(auth(req).userId);
  });

  app.delete("/cart", write, async (req) => {
    await emptyCart(auth(req).userId);
    return { ok: true };
  });
}
