import { pool } from "../../shared/db/pool.js";
import { withTx } from "../../shared/db/tx.js";
import { forbidden, notFound } from "../../shared/errors/app-error.js";
import type { AccountStatus } from "../../shared/permissions/roles.js";
import { createResetToken } from "../auth/service.js";
import { revokeAllRefresh } from "../auth/repo.js";
import { findById, setStatus } from "../users/repo.js";
import { writeAudit } from "./audit.repo.js";
import { listUsers } from "./repo.js";

export const users = (f: { role?: string; status?: string; q?: string }, limit: number, offset: number) =>
  listUsers(pool, f, limit, offset);

export async function changeStatus(actorId: string, targetId: string, status: AccountStatus, reason: string) {
  if (actorId === targetId) throw forbidden("You cannot change your own account status");
  await withTx(async (db) => {
    const target = await findById(db, targetId);
    if (!target) throw notFound("User not found");
    await setStatus(db, targetId, status);
    // Suspended and blocked users lose their sessions straight away.
    if (status === "suspended" || status === "blocked") await revokeAllRefresh(db, targetId);
    await writeAudit(db, {
      actorId,
      action: `user.${status}`,
      targetType: "user",
      targetId,
      details: { from: target.status, reason },
    });
  });
}

// Returns the raw token for delivery by the notifications phase. Audited like every admin action.
export async function triggerReset(actorId: string, targetId: string) {
  const target = await findById(pool, targetId);
  if (!target) throw notFound("User not found");
  const token = await createResetToken(targetId);
  await writeAudit(pool, { actorId, action: "user.reset_password", targetType: "user", targetId });
  return { email: target.email, token };
}
