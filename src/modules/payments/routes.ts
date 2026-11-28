import type { FastifyInstance } from "fastify";
import { z } from "zod";
import { env } from "../../config/env.js";
import { notFound } from "../../shared/errors/app-error.js";
import { authenticate, requireAdmin } from "../../shared/guards/auth.js";
import { isValidSignature } from "../../shared/paystack/signature.js";
import { offsetOf, paged, pageQuery } from "../../shared/validation/parse.js";
import { adminDetail, findByRef, listForAdmin, timeline } from "./repo.js";
import { handleTransferWebhook } from "../withdrawals/service.js";
import { verifyAndSettle } from "./service.js";

// Registered as its own plugin so the raw-body parser below only affects the webhook route.
export async function paystackWebhookRoutes(app: FastifyInstance) {
  app.removeContentTypeParser("application/json"); // drops the app-wide parser inside this plugin only
  app.addContentTypeParser("application/json", { parseAs: "string" }, (_req, body, done) => done(null, body));

  app.post("/webhooks/paystack", { config: { rateLimit: false } }, async (req, reply) => {
    const raw = typeof req.body === "string" ? req.body : "";
    if (!env.PAYSTACK_SECRET_KEY || !isValidSignature(raw, req.headers["x-paystack-signature"] as string | undefined, env.PAYSTACK_SECRET_KEY)) {
      return reply.status(400).send({ error: { code: "bad_signature", message: "Invalid signature" } });
    }
    let event: { event?: string; data?: { reference?: string } };
    try {
      event = JSON.parse(raw);
    } catch {
      return reply.status(400).send({ error: { code: "bad_body", message: "Invalid body" } });
    }

    // The webhook only says "look at this reference". The outcome always comes from Paystack's verify call.
    const ref = event.data?.reference;
    try {
      if (event.event === "charge.success" && ref && (await findByRef(ref))) await verifyAndSettle(ref);
      else if (event.event?.startsWith("transfer.") && ref) await handleTransferWebhook(ref, req.log);
    } catch (err) {
      req.log.error({ err, ref, event: event.event }, "webhook handling failed");
      return reply.status(500).send({ ok: false }); // Paystack retries on non-2xx
    }
    return { ok: true };
  });
}

const listQuery = pageQuery.extend({
  q: z.string().trim().max(60).optional(),
  status: z.enum(["initialized", "pending", "success", "failed", "abandoned", "held", "payable", "withdrawn"]).optional(),
  // "none" skips the exact count. The admin list asks for it, because it only shows the newest page.
  total: z.enum(["exact", "none"]).default("exact"),
});

// Read only: there is deliberately no route that edits a payment status.
export async function paymentAdminRoutes(app: FastifyInstance) {
  const guard = { preHandler: [authenticate, requireAdmin("payments.view")] };

  app.get("/admin/payments", guard, async (req) => {
    const q = listQuery.parse(req.query);
    const { rows, total } = await listForAdmin({ q: q.q, status: q.status }, q.pageSize, offsetOf(q), q.total === "exact");
    return paged(rows, total, q.page, q.pageSize);
  });

  app.get("/admin/payments/:ref", guard, async (req) => {
    const { ref } = z.object({ ref: z.string().max(40) }).parse(req.params);
    const payment = await findByRef(ref);
    if (!payment) throw notFound("Payment not found");
    const { orders, checkout } = await adminDetail(payment.checkout_id);
    return { ref, amountKobo: Number(payment.amount_kobo), paidAt: payment.paid_at, checkout, orders, timeline: await timeline(payment.id) };
  });
}
