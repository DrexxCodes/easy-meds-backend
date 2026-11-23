import { pool } from "../../shared/db/pool.js";
import { withTx, isUniqueViolation } from "../../shared/db/tx.js";
import { badRequest, conflict, notFound } from "../../shared/errors/app-error.js";
import { normaliseRegNumber } from "../../shared/security/normalise.js";
import type { UserRole } from "../../shared/permissions/roles.js";
import { writeAudit } from "../admin/audit.repo.js";
import { findById, setStatus } from "../users/repo.js";
import {
  findForUpdate, insertSubmission, latestForUser, listByStatus, setDecision, updateProfileNumber,
} from "./repo.js";
import type { VerificationKind, VerificationStatus } from "./types.js";

const allowedKinds: Record<UserRole, VerificationKind[]> = {
  customer: ["pcn"],
  wholesaler: ["cac", "premises"],
  admin: [],
};

// Which decisions are legal from each state. Rejected and revoked end the review: the user resubmits.
const transitions: Record<VerificationStatus, VerificationStatus[]> = {
  submitted: ["under_review", "verified", "rejected"],
  under_review: ["verified", "rejected"],
  verified: ["revoked"],
  rejected: [],
  revoked: [],
};

export const getMine = (userId: string) => latestForUser(pool, userId);

export async function resubmit(userId: string, role: UserRole, body: { kind: VerificationKind; number: string; documentKey?: string }) {
  if (!allowedKinds[role].includes(body.kind)) throw badRequest("That registration type does not apply to your account");
  const number = normaliseRegNumber(body.number);
  try {
    await withTx(async (db) => {
      const latest = await latestForUser(db, userId);
      if (latest && (latest.status === "submitted" || latest.status === "under_review")) {
        throw conflict("Your details are already being reviewed", "already_in_review");
      }
      if (latest?.status === "verified") throw conflict("You are already verified", "already_verified");
      await updateProfileNumber(db, userId, body.kind, number);
      await insertSubmission(db, { userId, kind: body.kind, number, documentKey: body.documentKey });
    });
  } catch (err) {
    if (isUniqueViolation(err)) throw conflict("That registration number is already used by another account", "reg_number_taken");
    throw err;
  }
}

export const queue = (status: VerificationStatus, limit: number, offset: number) => listByStatus(pool, status, limit, offset);

export async function decide(
  reviewerId: string,
  submissionId: string,
  decision: Exclude<VerificationStatus, "submitted">,
  reason?: string,
) {
  await withTx(async (db) => {
    const sub = await findForUpdate(db, submissionId);
    if (!sub) throw notFound("Submission not found");
    if (!transitions[sub.status].includes(decision)) {
      throw conflict(`Cannot move a ${sub.status} submission to ${decision}`, "invalid_transition");
    }
    await setDecision(db, sub.id, decision, reason ?? null, reviewerId);

    // Account status follows verification, but never overrides a suspension or block.
    const user = await findById(db, sub.user_id);
    if (user && user.status === "pending" && decision === "verified") await setStatus(db, user.id, "verified");
    if (user && user.status === "verified" && (decision === "rejected" || decision === "revoked")) {
      await setStatus(db, user.id, "pending");
    }

    await writeAudit(db, {
      actorId: reviewerId,
      action: `verification.${decision}`,
      targetType: "user",
      targetId: sub.user_id,
      details: { submissionId: sub.id, kind: sub.kind, reason: reason ?? null },
    });
  });
}
