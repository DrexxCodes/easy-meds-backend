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
  loyalty_flag: boolean; loyalty_effective: boolean; business_name: string; store_slug: string; admin_hidden: boolean;
};

const toAdminProduct = (r: AdminProductRow) => ({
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
  // True when Easy Meds has hidden the drug from buyers. The seller still has it.
  hidden: r.admin_hidden,
});

const listQuery = pageQuery.extend({
  q: z.string().trim().max(100).optional(),
  category: z.string().trim().max(60).optional(),
  loyalty: z.enum(["on", "off"]).optional(),
});

const visibilityBody = z
  .object({ hidden: z.boolean(), reason: z.string().trim().min(3).max(300).optional() })
  .refine((b) => !b.hidden || b.reason, { message: "Say why the drug is being hidden", path: ["reason"] });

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
    const items = (unwrapRows(res) as AdminProductRow[]).map(toAdminProduct);
    return paged(items, res.count ?? 0, page, pageSize);
  });

  // One drug with who bought it and what it brought in, by Lagos day, month and year.
  app.get("/admin/products/:id", guard, async (req) => {
    const { id } = uuidParam.parse(req.params);
    // Both queries start together, so the page waits for the slower one, not for both.
    const [found, stats] = await Promise.all([
      supabase.from("admin_products_v").select("*").eq("id", id).maybeSingle<AdminProductRow>(),
      supabase.rpc("admin_product_stats", { p_product: id }),
    ]);
    const row = unwrap(found);
    if (!row) throw notFound("Product not found");
    return { product: toAdminProduct(row), stats: unwrap(stats) };
  });

  // Hide a drug from buyers or show it again. Hiding needs a reason, which goes in the audit log.
  app.patch("/admin/products/:id/visibility", guard, async (req) => {
    const { id } = uuidParam.parse(req.params);
    const { hidden, reason } = visibilityBody.parse(req.body);
    try {
      unwrap(await supabase.rpc("product_set_hidden", { p_actor: auth(req).userId, p_product: id, p_hidden: hidden, p_audit: { hidden, reason: reason ?? null } }));
    } catch (err) {
      mapAppCode(err, { not_found: () => notFound("Product not found") });
    }
    return { ok: true };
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
