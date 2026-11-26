import { supabase } from "../../shared/supabase/client.js";
import { unwrap } from "../../shared/supabase/errors.js";
import type { ProductRow } from "./types.js";

type Filter = { q?: string; category?: string; storeSlug?: string; sort: "recent" | "price_asc" | "price_desc" };

// Public listing. Typo-tolerant search and ranking cannot be written with the query builder, so this is a SQL function
// that returns one page and the exact total together.
export async function searchPublic(f: Filter, limit: number, offset: number): Promise<{ rows: ProductRow[]; total: number }> {
  const out = unwrap(
    await supabase.rpc("catalog_search", {
      p_q: f.q ?? null, p_category: f.category ?? null, p_store: f.storeSlug ?? null, p_sort: f.sort, p_limit: limit, p_offset: offset,
    }),
  ) as { total: number; items: ProductRow[] };
  return { rows: out.items, total: Number(out.total) };
}

export async function findPublicById(id: string): Promise<ProductRow | null> {
  return unwrap(await supabase.from("product_listing_v").select("*").eq("id", id).eq("is_public", true).maybeSingle<ProductRow>());
}

export type StoreRow = { business_name: string; slug: string; state: string | null; city: string | null; address: string | null; about: string | null; product_count: number; logo_key: string | null; cover_key: string | null };

// Only verified wholesalers have a store row, so unverified, suspended and blocked stores resolve to nothing.
export async function findStore(slug: string): Promise<StoreRow | null> {
  return unwrap(await supabase.from("store_public_v").select("business_name, slug, state, city, address, about, product_count, logo_key, cover_key").eq("slug", slug).maybeSingle<StoreRow>());
}
