import type { FastifyInstance } from "fastify";
import { z } from "zod";
import { pool } from "../../shared/db/pool.js";
import { isUniqueViolation, withTx } from "../../shared/db/tx.js";
import { conflict, notFound } from "../../shared/errors/app-error.js";
import { auth, authenticate, requireAdmin } from "../../shared/guards/auth.js";
import { plainText } from "../../shared/security/plain-text.js";
import { uuidParam } from "../../shared/validation/parse.js";
import { writeAudit } from "../admin/audit.repo.js";
import { insertCategory, listCategories, updateCategory } from "./repo.js";

const createBody = z.object({
  name: plainText(60, 2),
  slug: z.string().trim().toLowerCase().regex(/^[a-z0-9-]{2,60}$/),
  sortOrder: z.number().int().min(0).max(1000).default(100),
});
const updateBody = z.object({ name: plainText(60, 2).optional(), sortOrder: z.number().int().min(0).max(1000).optional(), active: z.boolean().optional() });

export async function categoryAdminRoutes(app: FastifyInstance) {
  const guard = { preHandler: [authenticate, requireAdmin("catalog.manage")] };

  app.get("/admin/categories", guard, async () => ({ items: await listCategories(pool, true) }));

  app.post("/admin/categories", guard, async (req, reply) => {
    const body = createBody.parse(req.body);
    try {
      const id = await withTx(async (db) => {
        const id = await insertCategory(db, body);
        await writeAudit(db, { actorId: auth(req).userId, action: "category.create", targetType: "category", targetId: id, details: body });
        return id;
      });
      return reply.status(201).send({ id });
    } catch (err) {
      if (isUniqueViolation(err)) throw conflict("That category slug already exists", "slug_taken");
      throw err;
    }
  });

  app.patch("/admin/categories/:id", guard, async (req) => {
    const { id } = uuidParam.parse(req.params);
    const body = updateBody.parse(req.body);
    await withTx(async (db) => {
      if (!(await updateCategory(db, id, body))) throw notFound("Category not found");
      await writeAudit(db, { actorId: auth(req).userId, action: "category.update", targetType: "category", targetId: id, details: body });
    });
    return { ok: true };
  });
}
