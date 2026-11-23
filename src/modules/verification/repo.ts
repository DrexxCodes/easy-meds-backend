import type { Db } from "../../shared/db/pool.js";
import type { VerificationKind, VerificationRow, VerificationStatus } from "./types.js";

export async function latestForUser(db: Db, userId: string): Promise<VerificationRow | undefined> {
  return (
    await db.query<VerificationRow>(
      "SELECT * FROM verification_submissions WHERE user_id = $1 ORDER BY created_at DESC LIMIT 1",
      [userId],
    )
  ).rows[0];
}

export async function insertSubmission(
  db: Db,
  s: { userId: string; kind: VerificationKind; number: string; documentKey?: string | null },
) {
  await db.query(
    "INSERT INTO verification_submissions (user_id, kind, number, document_key) VALUES ($1,$2,$3,$4)",
    [s.userId, s.kind, s.number, s.documentKey ?? null],
  );
}

export async function findForUpdate(db: Db, id: string): Promise<VerificationRow | undefined> {
  return (await db.query<VerificationRow>("SELECT * FROM verification_submissions WHERE id = $1 FOR UPDATE", [id])).rows[0];
}

export async function setDecision(db: Db, id: string, status: VerificationStatus, reason: string | null, reviewerId: string) {
  await db.query(
    "UPDATE verification_submissions SET status=$2, reason=$3, reviewed_by=$4, reviewed_at=now() WHERE id=$1",
    [id, status, reason, reviewerId],
  );
}

export async function listByStatus(db: Db, status: VerificationStatus, limit: number, offset: number) {
  const { rows } = await db.query(
    `SELECT v.id, v.user_id, v.kind, v.number, v.document_key, v.status, v.reason, v.created_at,
            u.email, u.full_name, u.phone, u.role
       FROM verification_submissions v JOIN users u ON u.id = v.user_id
      WHERE v.status = $1 ORDER BY v.created_at ASC LIMIT $2 OFFSET $3`,
    [status, limit, offset],
  );
  return rows;
}

// Keeps the profile's regulatory number in step with the newest submission.
export async function updateProfileNumber(db: Db, userId: string, kind: VerificationKind, number: string) {
  if (kind === "pcn") {
    await db.query("UPDATE buyer_profiles SET pcn_number = $2 WHERE user_id = $1", [userId, number]);
  } else if (kind === "cac") {
    await db.query("UPDATE wholesaler_profiles SET cac_number = $2 WHERE user_id = $1", [userId, number]);
  } else {
    await db.query("UPDATE wholesaler_profiles SET premises_number = $2 WHERE user_id = $1", [userId, number]);
  }
}
