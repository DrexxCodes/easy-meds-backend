import type { FastifyInstance } from "fastify";
import { authenticate, auth, requireAdmin } from "../../shared/guards/auth.js";
import { isProd } from "../../config/env.js";
import { pool } from "../../shared/db/pool.js";
import { offsetOf, pageQuery, uuidParam } from "../../shared/validation/parse.js";
import { listAudit } from "./audit.repo.js";
import { statusBody, usersQuery } from "./schema.js";
import { changeStatus, triggerReset, users } from "./service.js";

export async function adminRoutes(app: FastifyInstance) {
  app.get("/admin/users", { preHandler: [authenticate, requireAdmin("users.view")] }, async (req) => {
    const { page, pageSize, ...filter } = usersQuery.parse(req.query);
    return { items: await users(filter, pageSize, offsetOf({ page, pageSize })) };
  });

  app.patch("/admin/users/:id/status", { preHandler: [authenticate, requireAdmin("users.status")] }, async (req) => {
    const { id } = uuidParam.parse(req.params);
    const body = statusBody.parse(req.body);
    await changeStatus(auth(req).userId, id, body.status, body.reason);
    return { ok: true };
  });

  app.post("/admin/users/:id/reset", { preHandler: [authenticate, requireAdmin("users.reset")] }, async (req) => {
    const { id } = uuidParam.parse(req.params);
    const { token } = await triggerReset(auth(req).userId, id);
    if (!isProd) req.log.info({ resetToken: token }, "dev only: password reset token");
    return { ok: true };
  });

  app.get("/admin/audit-log", { preHandler: [authenticate, requireAdmin("audit.view")] }, async (req) => {
    const q = pageQuery.parse(req.query);
    return { items: await listAudit(pool, q.pageSize, offsetOf(q)) };
  });
}
