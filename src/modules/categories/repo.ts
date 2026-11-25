import { supabase } from "../../shared/supabase/client.js";
import { unwrap } from "../../shared/supabase/errors.js";

export async function listCategories(includeInactive = false) {
  let q = supabase.from("categories").select("id, name, slug, sort_order, active");
  if (!includeInactive) q = q.eq("active", true);
  return unwrap(await q.order("sort_order").order("name"));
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
