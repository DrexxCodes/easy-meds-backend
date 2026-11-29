import type { FastifyInstance } from "fastify";
import { authenticate, auth, requireAdmin, requireRole } from "../../shared/guards/auth.js";
import { presignVerificationDocument } from "../../shared/storage/verification-documents.js";
import { offsetOf, paged, uuidParam } from "../../shared/validation/parse.js";
import { addDocument, decide, getMine, ownerFileUrl, queue, removeDocument, reviewerFileUrl } from "./service.js";
import { addDocumentBody, decisionBody, queueQuery, uploadBody } from "./schema.js";

const owner = { preHandler: [authenticate, requireRole("customer", "wholesaler")] };

export async function verificationRoutes(app: FastifyInstance) {
  app.get("/verification/me", owner, async (req) => ({ documents: await getMine(auth(req).userId) }));

  // Step 1 of adding a document: a single-use link to upload the file to. Step 2 is POST /verification/documents.
  app.post("/uploads/verification-document", owner, async (req) => {
    const body = uploadBody.parse(req.body);
    return presignVerificationDocument(auth(req).userId, body.contentType);
  });

  app.post("/verification/documents", owner, async (req, reply) => {
    const { userId, role } = auth(req);
    const id = await addDocument(userId, role, addDocumentBody.parse(req.body));
    return reply.status(201).send({ id });
  });

  app.delete("/verification/documents/:id", owner, async (req) => {
    await removeDocument(auth(req).userId, uuidParam.parse(req.params).id);
    return { ok: true };
  });

  app.get("/verification/documents/:id/file", owner, async (req) => ({ url: await ownerFileUrl(auth(req).userId, uuidParam.parse(req.params).id) }));

  // Reviewer routes (admin and verifier). Each document is checked by hand.
  app.get("/admin/verifications", { preHandler: [authenticate, requireAdmin("verification.review")] }, async (req) => {
    const q = queueQuery.parse(req.query);
    const { rows, total } = await queue(q.status, q.pageSize, offsetOf(q));
    return paged(rows, total, q.page, q.pageSize);
  });

  app.get("/admin/verifications/:id/file", { preHandler: [authenticate, requireAdmin("verification.review")] }, async (req) => ({
    url: await reviewerFileUrl(uuidParam.parse(req.params).id),
  }));

  app.post("/admin/verifications/:id/decision", { preHandler: [authenticate, requireAdmin("verification.review")] }, async (req) => {
    const { id } = uuidParam.parse(req.params);
    const body = decisionBody.parse(req.body);
    await decide(auth(req).userId, id, body.decision, body.reason);
    return { ok: true };
  });
}
