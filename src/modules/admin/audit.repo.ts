import type { Db } from "../../shared/db/pool.js";

export type AuditEntry = {
  actorId: string;
  action: string;
  targetType: string;
  targetId: string;
  details?: Record<string, unknown>;
};

// Always call with the transaction client so the log row commits with the change it describes.
export async function writeAudit(db: Db, e: AuditEntry) {
  await db.query(
    "INSERT INTO admin_audit_log (actor_id, action, target_type, target_id, details) VALUES ($1,$2,$3,$4,$5)",
    [e.actorId, e.action, e.targetType, e.targetId, JSON.stringify(e.details ?? {})],
  );
}

export async function listAudit(db: Db, limit: number, offset: number) {
  const { rows } = await db.query(
    `SELECT a.id, a.action, a.target_type, a.target_id, a.details, a.created_at, u.email AS actor_email
       FROM admin_audit_log a JOIN users u ON u.id = a.actor_id
      ORDER BY a.id DESC LIMIT $1 OFFSET $2`,
    [limit, offset],
  );
  return rows;
}
