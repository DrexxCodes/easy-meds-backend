import type { FastifyInstance } from "fastify";
import { auth, authenticate, requireAdmin, requireRole } from "../../shared/guards/auth.js";
import { pageQuery, uuidParam } from "../../shared/validation/parse.js";
import { adminListQuery, createReportBody, updateReportBody } from "./schema.js";
import { adminQueue, adminReport, fileReport, myReports, updateReport } from "./service.js";

// Buyers and wholesalers file reports and can see the status of their own. Admins work the queue.
export async function reportRoutes(app: FastifyInstance) {
  const members = { preHandler: [authenticate, requireRole("customer", "wholesaler")], config: { rateLimit: { max: 20, timeWindow: "1 hour" } } };

  app.post("/reports", members, async (req, reply) => reply.status(201).send(await fileReport(auth(req).userId, createReportBody.parse(req.body))));
  app.get("/reports/mine", { preHandler: members.preHandler }, async (req) => {
    const q = pageQuery.parse(req.query);
    return myReports(auth(req).userId, q.page, q.pageSize);
  });

  app.get("/admin/reports", { preHandler: [authenticate, requireAdmin("reports.view")] }, async (req) => {
    const q = adminListQuery.parse(req.query);
    return adminQueue(auth(req).adminRole, q.status, q.page, q.pageSize);
  });
  app.get("/admin/reports/:id", { preHandler: [authenticate, requireAdmin("reports.view")] }, async (req) =>
    adminReport(auth(req).adminRole, uuidParam.parse(req.params).id),
  );
  app.patch("/admin/reports/:id", { preHandler: [authenticate, requireAdmin("reports.manage")] }, async (req) =>
    updateReport(auth(req).userId, auth(req).adminRole, uuidParam.parse(req.params).id, updateReportBody.parse(req.body)),
  );
}
