import { supabase } from "../../shared/supabase/client.js";
import { unwrap } from "../../shared/supabase/errors.js";

export const LOYALTY_POLICIES = ["per_drug", "always_on", "always_off"] as const;
export type LoyaltyPolicy = (typeof LOYALTY_POLICIES)[number];

// The public list: only categories that are switched on.
export async function listCategories(includeInactive = false) {
  let q = supabase.from("categories").select("id, name, slug, sort_order, active");
  if (!includeInactive) q = q.eq("active", true);
  return unwrap(await q.order("sort_order").order("name"));
}

export type AdminCategoryRow = {
  id: string; name: string; slug: string; sort_order: number; active: boolean; loyalty_policy: LoyaltyPolicy; product_count: number;
};

// The admin list, with how many drugs sit in each category and its loyalty policy.
export async function listAdminCategories(): Promise<AdminCategoryRow[]> {
  return unwrap(await supabase.from("admin_categories_v").select("*").order("sort_order").order("name")) as AdminCategoryRow[];
}

export async function isActiveCategory(id: string): Promise<boolean> {
  const row = unwrap(await supabase.from("categories").select("id").eq("id", id).eq("active", true).maybeSingle());
  return row !== null;
}

// Both writes also record their audit entry inside the same SQL function.
export async function insertCategory(actorId: string, c: { name: string; slug: string; sortOrder: number }): Promise<string> {
  return unwrap(await supabase.rpc("category_create", { p_actor: actorId, p_name: c.name, p_slug: c.slug, p_sort: c.sortOrder, p_audit: c })) as string;
}

export async function updateCategory(actorId: string, id: string, c: { name?: string; sortOrder?: number; active?: boolean }) {
  unwrap(
    await supabase.rpc("category_update", {
      p_actor: actorId, p_id: id, p_name: c.name ?? null, p_sort: c.sortOrder ?? null, p_active: c.active ?? null, p_audit: c,
    }),
  );
}

export async function setCategoryLoyalty(actorId: string, id: string, policy: LoyaltyPolicy) {
  unwrap(await supabase.rpc("category_set_loyalty", { p_actor: actorId, p_id: id, p_policy: policy, p_audit: { policy } }));
}
