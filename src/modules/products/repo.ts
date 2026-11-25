import { supabase } from "../../shared/supabase/client.js";
import { likeEscape, unwrap, unwrapRows } from "../../shared/supabase/errors.js";
import type { ProductRow } from "../catalog/types.js";
import type { CreateProductBody, UpdateProductBody } from "./schema.js";

const COLUMNS: Record<string, string> = {
  name: "name", genericName: "generic_name", description: "description", packDescription: "pack_description",
  categoryId: "category_id", priceKobo: "price_kobo", stock: "stock", expiryDate: "expiry_date",
  drugClass: "drug_class", eligibleForPoints: "eligible_for_points", status: "status",
};

// Only the keys the caller sent, under column names. A key sent as null clears that column.
function toColumns(b: Record<string, unknown>): Record<string, unknown> {
  const out: Record<string, unknown> = {};
  for (const [key, col] of Object.entries(COLUMNS)) if (b[key] !== undefined) out[col] = b[key];
  return out;
}

// Product and images are one SQL function, so a product never exists with half its images.
export async function insertProduct(wholesalerId: string, b: CreateProductBody): Promise<string> {
  const { imageKeys, ...fields } = b;
  return unwrap(
    await supabase.rpc("product_create", {
      p_wholesaler: wholesalerId,
      p_fields: { ...toColumns({ ...fields, categoryId: fields.categoryId ?? null, genericName: fields.genericName ?? null, description: fields.description ?? null, packDescription: fields.packDescription ?? null }) },
      p_image_keys: imageKeys,
    }),
  ) as string;
}

// Always scoped by wholesaler_id inside the function, so one wholesaler can never touch another's product.
// Raises not_found for a missing, foreign or archived product. imageKeys undefined leaves the images alone.
export async function updateOwn(wholesalerId: string, id: string, b: UpdateProductBody) {
  const { imageKeys, ...fields } = b;
  unwrap(await supabase.rpc("product_update", { p_wholesaler: wholesalerId, p_id: id, p_fields: toColumns(fields), p_image_keys: imageKeys ?? null }));
}

export async function archiveOwn(wholesalerId: string, id: string): Promise<boolean> {
  const rows = unwrapRows(
    await supabase.from("products").update({ status: "archived", updated_at: new Date().toISOString() })
      .eq("id", id).eq("wholesaler_id", wholesalerId).neq("status", "archived").select("id"),
  );
  return rows.length === 1;
}

export async function findOwn(wholesalerId: string, id: string): Promise<ProductRow | null> {
  return unwrap(await supabase.from("product_listing_v").select("*").eq("id", id).eq("wholesaler_id", wholesalerId).maybeSingle<ProductRow>());
}

export async function listOwn(wholesalerId: string, f: { status?: string; q?: string }, limit: number, offset: number) {
  let q = supabase.from("product_listing_v").select("*", { count: "exact" }).eq("wholesaler_id", wholesalerId);
  q = f.status ? q.eq("status", f.status) : q.neq("status", "archived");
  if (f.q) q = q.ilike("name", `%${likeEscape(f.q)}%`);
  const res = await q.order("created_at", { ascending: false }).range(offset, offset + limit - 1);
  return { rows: unwrapRows(res) as ProductRow[], total: res.count ?? 0 };
}
