import type { Db } from "../../shared/db/pool.js";

type UserFilter = { role?: string; status?: string; q?: string };

export async function listUsers(db: Db, f: UserFilter, limit: number, offset: number) {
  const where: string[] = [];
  const args: unknown[] = [];
  if (f.role) { args.push(f.role); where.push(`u.role = $${args.length}`); }
  if (f.status) { args.push(f.status); where.push(`u.status = $${args.length}`); }
  if (f.q) {
    args.push(`%${f.q}%`);
    where.push(`(u.email ILIKE $${args.length} OR u.full_name ILIKE $${args.length} OR w.business_name ILIKE $${args.length} OR w.slug ILIKE $${args.length})`);
  }
  args.push(limit, offset);
  const { rows } = await db.query(
    `SELECT u.id, u.email, u.full_name, u.phone, u.role, u.admin_role, u.status, u.created_at,
            w.business_name, w.slug
       FROM users u LEFT JOIN wholesaler_profiles w ON w.user_id = u.id
      ${where.length ? "WHERE " + where.join(" AND ") : ""}
      ORDER BY u.created_at DESC LIMIT $${args.length - 1} OFFSET $${args.length}`,
    args,
  );
  return rows;
}
