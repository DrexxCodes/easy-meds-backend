import type { Db } from "../../shared/db/pool.js";
import type { AccountStatus } from "../../shared/permissions/roles.js";
import type { UserRow } from "./types.js";

export async function findById(db: Db, id: string): Promise<UserRow | undefined> {
  return (await db.query<UserRow>("SELECT * FROM users WHERE id = $1", [id])).rows[0];
}

export async function findByEmail(db: Db, email: string): Promise<UserRow | undefined> {
  return (await db.query<UserRow>("SELECT * FROM users WHERE email = $1", [email])).rows[0];
}

export async function setStatus(db: Db, id: string, status: AccountStatus) {
  await db.query("UPDATE users SET status = $2, updated_at = now() WHERE id = $1", [id, status]);
}

export async function getProfile(db: Db, id: string) {
  const { rows } = await db.query(
    `SELECT b.pcn_number, b.business_name AS buyer_business, w.business_name AS wholesaler_business,
            w.slug, w.cac_number, w.premises_number, w.city, w.about
       FROM users u
       LEFT JOIN buyer_profiles b ON b.user_id = u.id
       LEFT JOIN wholesaler_profiles w ON w.user_id = u.id
      WHERE u.id = $1`,
    [id],
  );
  return rows[0];
}
