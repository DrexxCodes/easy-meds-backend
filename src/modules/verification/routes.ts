import type { FastifyInstance } from "fastify";
import { authenticate, auth, requireAdmin, requireRole } from "../../shared/guards/auth.js";
import { offsetOf, paged, uuidParam } from "../../shared/validation/parse.js";
import { decide, getMine, queue, resubmit } from "./service.js";
import { decisionBody, queueQuery, resubmitBody } from "./schema.js";

export async function verificationRoutes(app: FastifyInstance) {
  app.get("/verification/me", { preHandler: [authenticate, requireRole("customer", "wholesaler")] }, async (req) =>
    (await getMine(auth(req).userId)) ?? null,
  );

  app.post("/verification", { preHandler: [authenticate, requireRole("customer", "wholesaler")] }, async (req, reply) => {
    const { userId, role } = auth(req);
    await resubmit(userId, role, resubmitBody.parse(req.body));
    return reply.status(201).send({ ok: true });
  });

  // Reviewer routes (admin and verifier). Verification is by hand: the PCN, CAC and Premises portals have no API.
  app.get("/admin/verifications", { preHandler: [authenticate, requireAdmin("verification.review")] }, async (req) => {
    const q = queueQuery.parse(req.query);
    const { rows, total } = await queue(q.status, q.pageSize, offsetOf(q));
    return paged(rows, total, q.page, q.pageSize);
  });

  app.post("/admin/verifications/:id/decision", { preHandler: [authenticate, requireAdmin("verification.review")] }, async (req) => {
    const { id } = uuidParam.parse(req.params);
    const body = decisionBody.parse(req.body);
    await decide(auth(req).userId, id, body.decision, body.reason);
    return { ok: true };
  });
}
