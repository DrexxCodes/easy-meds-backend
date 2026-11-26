import type { FastifyInstance } from "fastify";
import { z } from "zod";
import { conflict, notFound } from "../../shared/errors/app-error.js";
import { auth, authenticate, requireAdmin } from "../../shared/guards/auth.js";
import { plainText } from "../../shared/security/plain-text.js";
import { isUniqueViolation, mapAppCode } from "../../shared/supabase/errors.js";
import { uuidParam } from "../../shared/validation/parse.js";
import { insertCategory, listAdminCategories, LOYALTY_POLICIES, setCategoryLoyalty, updateCategory } from "./repo.js";

const createBody = z.object({
  name: plainText(60, 2),
  slug: z.string().trim().toLowerCase().regex(/^[a-z0-9-]{2,60}$/),
  sortOrder: z.number().int().min(0).max(1000).default(100),
  loyaltyPolicy: z.enum(LOYALTY_POLICIES).optional(),
});
const updateBody = z.object({
  name: plainText(60, 2).optional(),
  sortOrder: z.number().int().min(0).max(1000).optional(),
  active: z.boolean().optional(),
  loyaltyPolicy: z.enum(LOYALTY_POLICIES).optional(),
});

export async function categoryAdminRoutes(app: FastifyInstance) {
  const guard = { preHandler: [authenticate, requireAdmin("catalog.manage")] };

  app.get("/admin/categories", guard, async () => ({
    items: (await listAdminCategories()).map((c) => ({
      id: c.id, name: c.name, slug: c.slug, sortOrder: c.sort_order, active: c.active, loyaltyPolicy: c.loyalty_policy, productCount: c.product_count,
    })),
  }));

  app.post("/admin/categories", guard, async (req, reply) => {
    const { loyaltyPolicy, ...body } = createBody.parse(req.body);
    try {
      const id = await insertCategory(auth(req).userId, body);
      if (loyaltyPolicy && loyaltyPolicy !== "per_drug") await setCategoryLoyalty(auth(req).userId, id, loyaltyPolicy);
      return reply.status(201).send({ id });
    } catch (err) {
      if (isUniqueViolation(err)) throw conflict("That category slug already exists", "slug_taken");
      throw err;
    }
  });

  app.patch("/admin/categories/:id", guard, async (req) => {
    const { id } = uuidParam.parse(req.params);
    const { loyaltyPolicy, ...body } = updateBody.parse(req.body);
    try {
      if (Object.keys(body).length) await updateCategory(auth(req).userId, id, body);
      if (loyaltyPolicy) await setCategoryLoyalty(auth(req).userId, id, loyaltyPolicy);
    } catch (err) {
      mapAppCode(err, { not_found: () => notFound("Category not found") });
    }
    return { ok: true };
  });
}

