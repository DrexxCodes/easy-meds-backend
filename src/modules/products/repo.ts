import type { Db } from "../../shared/db/pool.js";
import { PRODUCT_SELECT } from "../catalog/repo.js";
import type { ProductRow } from "../catalog/types.js";
import type { CreateProductBody, UpdateProductBody } from "./schema.js";

export async function insertProduct(db: Db, wholesalerId: string, b: CreateProductBody) {
  const { rows } = await db.query<{ id: string }>(
    `INSERT INTO products (wholesaler_id, category_id, name, generic_name, description, pack_description,
                           price_kobo, stock, expiry_date, drug_class, eligible_for_points, status)
     VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11,$12) RETURNING id`,
    [wholesalerId, b.categoryId ?? null, b.name, b.genericName ?? null, b.description ?? null, b.packDescription ?? null,
     b.priceKobo, b.stock, b.expiryDate, b.drugClass, b.eligibleForPoints, b.status],
  );
  return rows[0]!.id;
}

const COLUMNS: Record<string, string> = {
  name: "name", genericName: "generic_name", description: "description", packDescription: "pack_description",
  categoryId: "category_id", priceKobo: "price_kobo", stock: "stock", expiryDate: "expiry_date",
  drugClass: "drug_class", eligibleForPoints: "eligible_for_points", status: "status",
};

// Always scoped by wholesaler_id so one wholesaler can never touch another's product.
export async function updateOwn(db: Db, wholesalerId: string, id: string, b: UpdateProductBody) {
  const sets: string[] = [];
  const args: unknown[] = [id, wholesalerId];
  for (const [key, col] of Object.entries(COLUMNS)) {
    const v = (b as Record<string, unknown>)[key];
    if (v !== undefined) { args.push(v); sets.push(`${col} = $${args.length}`); }
  }
  if (!sets.length) return true;
  const { rowCount } = await db.query(
    `UPDATE products SET ${sets.join(", ")}, updated_at = now() WHERE id = $1 AND wholesaler_id = $2 AND status <> 'archived'`,
    args,
  );
  return rowCount === 1;
}

export async function archiveOwn(db: Db, wholesalerId: string, id: string) {
  const { rowCount } = await db.query(
    "UPDATE products SET status = 'archived', updated_at = now() WHERE id = $1 AND wholesaler_id = $2 AND status <> 'archived'",
    [id, wholesalerId],
  );
  return rowCount === 1;
}

export async function replaceImages(db: Db, productId: string, keys: string[]) {
  await db.query("DELETE FROM product_images WHERE product_id = $1", [productId]);
  for (const [i, key] of keys.entries()) {
    await db.query("INSERT INTO product_images (product_id, storage_key, position) VALUES ($1,$2,$3)", [productId, key, i]);
  }
}

export async function findOwn(db: Db, wholesalerId: string, id: string) {
  const { rows } = await db.query<ProductRow>(`${PRODUCT_SELECT} WHERE p.id = $1 AND p.wholesaler_id = $2`, [id, wholesalerId]);
  return rows[0];
}

export async function listOwn(db: Db, wholesalerId: string, f: { status?: string; q?: string }, limit: number, offset: number) {
  const args: unknown[] = [wholesalerId];
  const where = ["p.wholesaler_id = $1", f.status ? "p.status = $2" : "p.status <> 'archived'"];
  if (f.status) args.push(f.status);
  if (f.q) { args.push(`%${f.q.replace(/[%_\\]/g, "\\$&")}%`); where.push(`p.name ILIKE $${args.length}`); }
  args.push(limit, offset);
  const { rows } = await db.query<ProductRow>(
    `${PRODUCT_SELECT.replace("SELECT p.*,", "SELECT count(*) OVER() AS total, p.*,")}
      WHERE ${where.join(" AND ")} ORDER BY p.created_at DESC LIMIT $${args.length - 1} OFFSET $${args.length}`,
    args,
  );
  return rows;
}
