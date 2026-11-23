import { pool } from "../../shared/db/pool.js";
import { notFound } from "../../shared/errors/app-error.js";
import { toProductDto } from "./dto.js";
import { findPublicById, findStore, listPublic } from "./repo.js";
import type { ListQuery } from "./schema.js";

export async function searchProducts(q: ListQuery, storeSlug?: string) {
  const rows = await listPublic(pool, { q: q.q, category: q.category, storeSlug, sort: q.sort }, q.pageSize, (q.page - 1) * q.pageSize);
  return { items: rows.map(toProductDto), total: Number(rows[0]?.total ?? 0), page: q.page, pageSize: q.pageSize };
}

export async function getProduct(id: string) {
  const row = await findPublicById(pool, id);
  if (!row) throw notFound("Product not found");
  return toProductDto(row);
}

// Unverified, suspended or blocked wholesalers resolve to 404, so the storefront shows "unavailable".
export async function getStore(slug: string) {
  const s = await findStore(pool, slug);
  if (!s) throw notFound("Store not found");
  return { name: s.business_name, slug: s.slug, city: s.city, about: s.about, productCount: Number(s.product_count) };
}
