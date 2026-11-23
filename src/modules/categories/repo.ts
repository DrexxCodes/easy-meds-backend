import type { Db } from "../../shared/db/pool.js";

export async function listCategories(db: Db, includeInactive = false) {
  const { rows } = await db.query(
    `SELECT id, name, slug, sort_order, active FROM categories ${includeInactive ? "" : "WHERE active"} ORDER BY sort_order, name`,
  );
  return rows;
}

export async function insertCategory(db: Db, c: { name: string; slug: string; sortOrder: number }) {
  const { rows } = await db.query<{ id: string }>(
    "INSERT INTO categories (name, slug, sort_order) VALUES ($1,$2,$3) RETURNING id",
    [c.name, c.slug, c.sortOrder],
  );
  return rows[0]!.id;
}

export async function updateCategory(db: Db, id: string, c: { name?: string; sortOrder?: number; active?: boolean }) {
  const { rowCount } = await db.query(
    `UPDATE categories SET name = COALESCE($2, name), sort_order = COALESCE($3, sort_order), active = COALESCE($4, active) WHERE id = $1`,
    [id, c.name ?? null, c.sortOrder ?? null, c.active ?? null],
  );
  return rowCount === 1;
}
