import { notFound } from "../../shared/errors/app-error.js";
import { assetUrl } from "../../shared/storage/product-images.js";
import { toProductDto } from "./dto.js";
import { findPublicById, findStore, searchPublic } from "./repo.js";
import type { ListQuery } from "./schema.js";

export async function searchProducts(q: ListQuery, storeSlug?: string) {
  const { rows, total } = await searchPublic({ q: q.q, category: q.category, storeSlug, sort: q.sort }, q.pageSize, (q.page - 1) * q.pageSize);
  return { items: rows.map(toProductDto), total, page: q.page, pageSize: q.pageSize };
}

export async function getProduct(id: string) {
  const row = await findPublicById(id);
  if (!row) throw notFound("Product not found");
  return toProductDto(row);
}

// Unverified, suspended or blocked wholesalers resolve to 404, so the storefront shows "unavailable".
export async function getStore(slug: string) {
  const s = await findStore(slug);
  if (!s) throw notFound("Store not found");
  return {
    name: s.business_name, slug: s.slug, state: s.state, city: s.city, address: s.address, about: s.about, productCount: Number(s.product_count),
    // null means the web app draws its generated logo and shows the default cover.
    logoUrl: s.logo_key ? assetUrl(s.logo_key) : null,
    coverUrl: s.cover_key ? assetUrl(s.cover_key) : null,
  };
}
