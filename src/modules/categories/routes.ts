import type { FastifyInstance } from "fastify";
import { z } from "zod";
import { conflict, notFound } from "../../shared/errors/app-error.js";
import { auth, authenticate, requireAdmin } from "../../shared/guards/auth.js";
import { plainText } from "../../shared/security/plain-text.js";
import { isUniqueViolation, mapAppCode } from "../../shared/supabase/errors.js";
import { uuidParam } from "../../shared/validation/parse.js";
import { insertCategory, listCategories, updateCategory } from "./repo.js";

const createBody = z.object({
  name: plainText(60, 2),
  slug: z.string().trim().toLowerCase().regex(/^[a-z0-9-]{2,60}$/),
  sortOrder: z.number().int().min(0).max(1000).default(100),
});
const updateBody = z.object({ name: plainText(60, 2).optional(), sortOrder: z.number().int().min(0).max(1000).optional(), active: z.boolean().optional() });

export async function categoryAdminRoutes(app: FastifyInstance) {
  const guard = { preHandler: [authenticate, requireAdmin("catalog.manage")] };

  app.get("/admin/categories", guard, async () => ({ items: await listCategories(true) }));

  app.post("/admin/categories", guard, async (req, reply) => {
    const body = createBody.parse(req.body);
    try {
      const id = await insertCategory(auth(req).userId, body);
      return reply.status(201).send({ id });
    } catch (err) {
      if (isUniqueViolation(err)) throw conflict("That category slug already exists", "slug_taken");
      throw err;
    }
  });

  app.patch("/admin/categories/:id", guard, async (req) => {
    const { id } = uuidParam.parse(req.params);
    const body = updateBody.parse(req.body);
    try {
      await updateCategory(auth(req).userId, id, body);
    } catch (err) {
      mapAppCode(err, { not_found: () => notFound("Category not found") });
    }
    return { ok: true };
  });
}
