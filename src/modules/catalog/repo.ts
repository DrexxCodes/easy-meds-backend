import type { Db } from "../../shared/db/pool.js";
import type { ProductRow } from "./types.js";

// Shared SELECT used by public and wholesaler listings so both return the same shape.
export const PRODUCT_SELECT = `
  SELECT p.*, c.name AS category_name, c.slug AS category_slug,
         w.business_name, w.slug AS store_slug, w.city,
         COALESCE((SELECT array_agg(i.storage_key ORDER BY i.position) FROM product_images i WHERE i.product_id = p.id), '{}') AS image_keys
    FROM products p
    JOIN wholesaler_profiles w ON w.user_id = p.wholesaler_id
    LEFT JOIN categories c ON c.id = p.category_id`;

// A product is public only when it is active, in date, and its wholesaler is verified.
const PUBLIC_WHERE = `p.status = 'active' AND p.expiry_date > CURRENT_DATE
  AND EXISTS (SELECT 1 FROM users u WHERE u.id = p.wholesaler_id AND u.status = 'verified')`;

type Filter = { q?: string; category?: string; storeSlug?: string; sort: "recent" | "price_asc" | "price_desc" };

export async function listPublic(db: Db, f: Filter, limit: number, offset: number) {
  const where = [PUBLIC_WHERE];
  const args: unknown[] = [];
  let order = "p.created_at DESC";
  if (f.q) {
    args.push(`%${f.q.replace(/[%_\\]/g, "\\$&")}%`, f.q);
    where.push(`(p.name ILIKE $1 OR p.generic_name ILIKE $1 OR p.name % $2 OR p.generic_name % $2)`);
    order = `GREATEST(similarity(p.name, $2), similarity(COALESCE(p.generic_name, ''), $2)) DESC, p.created_at DESC`;
  }
  if (f.category) { args.push(f.category); where.push(`c.slug = $${args.length}`); }
  if (f.storeSlug) { args.push(f.storeSlug); where.push(`w.slug = $${args.length}`); }
  if (f.sort === "price_asc") order = "p.price_kobo ASC, p.created_at DESC";
  if (f.sort === "price_desc") order = "p.price_kobo DESC, p.created_at DESC";
  args.push(limit, offset);
  const { rows } = await db.query<ProductRow>(
    `${PRODUCT_SELECT.replace("SELECT p.*,", "SELECT count(*) OVER() AS total, p.*,")}
      WHERE ${where.join(" AND ")} ORDER BY ${order} LIMIT $${args.length - 1} OFFSET $${args.length}`,
    args,
  );
  return rows;
}

export async function findPublicById(db: Db, id: string) {
  const { rows } = await db.query<ProductRow>(`${PRODUCT_SELECT} WHERE p.id = $1 AND ${PUBLIC_WHERE}`, [id]);
  return rows[0];
}

export async function findStore(db: Db, slug: string) {
  const { rows } = await db.query<{ business_name: string; slug: string; city: string | null; about: string | null; product_count: string }>(
    `SELECT w.business_name, w.slug, w.city, w.about,
            (SELECT count(*) FROM products p WHERE p.wholesaler_id = w.user_id AND ${PUBLIC_WHERE}) AS product_count
       FROM wholesaler_profiles w JOIN users u ON u.id = w.user_id
      WHERE w.slug = $1 AND u.status = 'verified'`,
    [slug],
  );
  return rows[0];
}
