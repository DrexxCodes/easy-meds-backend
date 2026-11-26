import type { FastifyInstance } from "fastify";
import { z } from "zod";
import { notFound } from "../../shared/errors/app-error.js";
import { auth, authenticate, requireAdmin } from "../../shared/guards/auth.js";
import { supabase } from "../../shared/supabase/client.js";
import { likeEscape, mapAppCode, unwrap, unwrapRows } from "../../shared/supabase/errors.js";
import { offsetOf, paged, pageQuery, uuidParam } from "../../shared/validation/parse.js";

type AdminProductRow = {
  id: string; name: string; generic_name: string | null; status: string; price_kobo: number; stock: number;
  category_id: string | null; category_name: string | null; category_slug: string | null; category_loyalty_policy: string | null;
  loyalty_flag: boolean; loyalty_effective: boolean; business_name: string; store_slug: string;
};

const listQuery = pageQuery.extend({
  q: z.string().trim().max(100).optional(),
  category: z.string().trim().max(60).optional(),
  loyalty: z.enum(["on", "off"]).optional(),
});

// Drugs for the super admin, with the loyalty flag of each. Only a super admin can reach these (catalog.manage).
export async function catalogAdminRoutes(app: FastifyInstance) {
  const guard = { preHandler: [authenticate, requireAdmin("catalog.manage")] };

  app.get("/admin/products", guard, async (req) => {
    const { page, pageSize, q, category, loyalty } = listQuery.parse(req.query);
    let query = supabase.from("admin_products_v").select("*", { count: "exact" });
    if (q) query = query.ilike("search_text", `%${likeEscape(q.toLowerCase())}%`);
    if (category) query = query.eq("category_slug", category);
    if (loyalty) query = query.eq("loyalty_effective", loyalty === "on");
    const res = await query.order("created_at", { ascending: false }).range(offsetOf({ page, pageSize }), offsetOf({ page, pageSize }) + pageSize - 1);
    const items = (unwrapRows(res) as AdminProductRow[]).map((r) => ({
      id: r.id,
      name: r.name,
      genericName: r.generic_name,
      status: r.status,
      priceKobo: Number(r.price_kobo),
      stock: r.stock,
      store: { name: r.business_name, slug: r.store_slug },
      category: r.category_id ? { id: r.category_id, name: r.category_name, slug: r.category_slug, loyaltyPolicy: r.category_loyalty_policy } : null,
      // loyaltyFlag is the drug's own switch. loyaltyEffective is what buyers get: a category set to always on or always
      // off decides for every drug in it.
      loyaltyFlag: r.loyalty_flag,
      loyaltyEffective: r.loyalty_effective,
    }));
    return paged(items, res.count ?? 0, page, pageSize);
  });

  app.patch("/admin/products/:id/loyalty", guard, async (req) => {
    const { id } = uuidParam.parse(req.params);
    const { eligible } = z.object({ eligible: z.boolean() }).parse(req.body);
    try {
      unwrap(await supabase.rpc("product_set_loyalty", { p_actor: auth(req).userId, p_product: id, p_eligible: eligible, p_audit: { eligible } }));
    } catch (err) {
      mapAppCode(err, { not_found: () => notFound("Product not found") });
    }
    return { ok: true };
  });
}
