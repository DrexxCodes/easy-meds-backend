import type { Db } from "../../shared/db/pool.js";
import type { UserRole } from "../../shared/permissions/roles.js";

export async function insertUser(db: Db, u: { email: string; passwordHash: string; fullName: string; phone: string; role: UserRole }) {
  const { rows } = await db.query<{ id: string }>(
    "INSERT INTO users (email, password_hash, full_name, phone, role) VALUES ($1,$2,$3,$4,$5) RETURNING id",
    [u.email, u.passwordHash, u.fullName, u.phone, u.role],
  );
  return rows[0]!.id;
}

export const insertBuyerProfile = (db: Db, userId: string, pcn: string, businessName?: string) =>
  db.query("INSERT INTO buyer_profiles (user_id, pcn_number, business_name) VALUES ($1,$2,$3)", [userId, pcn, businessName ?? null]);

export const insertWholesalerProfile = (
  db: Db,
  p: { userId: string; businessName: string; slug: string; cac: string | null; premises: string | null; city?: string },
) =>
  db.query(
    "INSERT INTO wholesaler_profiles (user_id, business_name, slug, cac_number, premises_number, city) VALUES ($1,$2,$3,$4,$5,$6)",
    [p.userId, p.businessName, p.slug, p.cac, p.premises, p.city ?? null],
  );

export const insertRefresh = (db: Db, userId: string, tokenHash: string, expiresAt: Date) =>
  db.query("INSERT INTO refresh_tokens (user_id, token_hash, expires_at) VALUES ($1,$2,$3)", [userId, tokenHash, expiresAt]);

export async function consumeRefresh(db: Db, tokenHash: string): Promise<string | undefined> {
  // Single statement so a token can only be used once, even under a race.
  const { rows } = await db.query<{ user_id: string }>(
    "UPDATE refresh_tokens SET revoked_at = now() WHERE token_hash = $1 AND revoked_at IS NULL AND expires_at > now() RETURNING user_id",
    [tokenHash],
  );
  return rows[0]?.user_id;
}

export const revokeRefreshByHash = (db: Db, tokenHash: string) =>
  db.query("UPDATE refresh_tokens SET revoked_at = now() WHERE token_hash = $1 AND revoked_at IS NULL", [tokenHash]);

export const revokeAllRefresh = (db: Db, userId: string) =>
  db.query("UPDATE refresh_tokens SET revoked_at = now() WHERE user_id = $1 AND revoked_at IS NULL", [userId]);

export const insertReset = (db: Db, userId: string, tokenHash: string, expiresAt: Date) =>
  db.query("INSERT INTO password_resets (user_id, token_hash, expires_at) VALUES ($1,$2,$3)", [userId, tokenHash, expiresAt]);

export async function consumeReset(db: Db, tokenHash: string): Promise<string | undefined> {
  const { rows } = await db.query<{ user_id: string }>(
    "UPDATE password_resets SET used_at = now() WHERE token_hash = $1 AND used_at IS NULL AND expires_at > now() RETURNING user_id",
    [tokenHash],
  );
  return rows[0]?.user_id;
}

export const updatePassword = (db: Db, userId: string, passwordHash: string) =>
  db.query("UPDATE users SET password_hash = $2, updated_at = now() WHERE id = $1", [userId, passwordHash]);
