import { conflict, forbidden, notFound } from "../../shared/errors/app-error.js";
import type { AccountStatus } from "../../shared/permissions/roles.js";
import { supabase } from "../../shared/supabase/client.js";
import { mapAppCode } from "../../shared/supabase/errors.js";
import { adminSendReset } from "../auth/service.js";
import { findById } from "../users/repo.js";
import { writeAudit } from "./audit.repo.js";
import { listUsers, setStatusWithAudit } from "./repo.js";

// Far longer than any account will live. Supabase Auth refuses sign in and refresh for a banned user.
const BAN_FOREVER = "876000h";

export const users = (f: { role?: string; status?: string; q?: string }, limit: number, offset: number) => listUsers(f, limit, offset);

async function setBan(userId: string, banned: boolean) {
  const { error } = await supabase.auth.admin.updateUserById(userId, { ban_duration: banned ? BAN_FOREVER : "none" });
  if (error) throw error;
}

// Order matters when the ban and the status change cannot be one transaction: the safe state is always "blocked in
// the database". So a block writes the status first and bans second, and an unblock lifts the ban first. The API
// also reads the live status on every request, so a blocked account is refused even before the ban lands.
export async function changeStatus(actorId: string, targetId: string, status: AccountStatus, reason: string) {
  if (actorId === targetId) throw forbidden("You cannot change your own account status");
  const target = await findById(targetId);
  if (!target) throw notFound("User not found");

  if (target.status === "blocked" && status !== "blocked") await setBan(targetId, false);
  try {
    await setStatusWithAudit(actorId, targetId, status, reason);
  } catch (err) {
    mapAppCode(err, {
      not_found: () => notFound("User not found"),
      not_verified: () => conflict("This account has no approved verification. Restore it to pending instead.", "not_verified"),
    });
  }
  if (status === "blocked") await setBan(targetId, true);
}

// Supabase emails the user a reset link. Audited like every admin action.
export async function triggerReset(actorId: string, targetId: string) {
  const target = await findById(targetId);
  if (!target) throw notFound("User not found");
  await adminSendReset(target.email);
  await writeAudit({ actorId, action: "user.reset_password", targetType: "user", targetId });
}
