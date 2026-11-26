import type { FastifyInstance } from "fastify";
import { forbidden, notFound } from "../../shared/errors/app-error.js";
import { auth, authenticate, requireRole, requireVerified } from "../../shared/guards/auth.js";
import { findByRef } from "../payments/repo.js";
import { verifyAndSettle } from "../payments/service.js";
import { findById } from "../users/repo.js";
import { checkoutBody, previewQuery, verifyBody } from "./schema.js";
import { createCheckout, previewCheckout } from "./service.js";

export async function checkoutRoutes(app: FastifyInstance) {
  const guard = { preHandler: [authenticate, requireRole("customer"), requireVerified] };

  app.get("/checkout/preview", guard, async (req) => previewCheckout(auth(req).userId, previewQuery.parse(req.query).tierId));

  app.post("/checkout", { ...guard, config: { rateLimit: { max: 10, timeWindow: "1 minute" } } }, async (req, reply) => {
    const body = checkoutBody.parse(req.body);
    const user = await findById(auth(req).userId);
    if (!user) throw notFound();
    return reply.status(201).send(await createCheckout({ id: user.id, email: user.email }, body));
  });

  // Called by the page Paystack returns the buyer to. The webhook does the same job, whichever arrives first wins.
  app.post("/checkout/verify", { preHandler: [authenticate, requireRole("customer")] }, async (req) => {
    const { ref } = verifyBody.parse(req.body);
    const payment = await findByRef(ref);
    if (!payment || payment.buyer_id !== auth(req).userId) throw forbidden();
    const status = await verifyAndSettle(ref);
    return { ref, status, paid: status === "held" || status === "success" || status === "payable" || status === "withdrawn" };
  });

  app.get("/checkout/status/:ref", { preHandler: [authenticate, requireRole("customer")] }, async (req) => {
    const { ref } = verifyBody.parse(req.params);
    const payment = await findByRef(ref);
    if (!payment || payment.buyer_id !== auth(req).userId) throw forbidden();
    return { ref, status: payment.status };
  });
}
