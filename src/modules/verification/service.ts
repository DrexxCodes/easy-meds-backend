import { badRequest, conflict, notFound } from "../../shared/errors/app-error.js";
import { normaliseRegNumber } from "../../shared/security/normalise.js";
import type { UserRole } from "../../shared/permissions/roles.js";
import { isUniqueViolation, mapAppCode } from "../../shared/supabase/errors.js";
import { decideAtomic, findById, latestForUser, listByStatus, resubmitAtomic } from "./repo.js";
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

export const getMine = (userId: string) => latestForUser(userId);

export async function resubmit(userId: string, role: UserRole, body: { kind: VerificationKind; number: string; documentKey?: string }) {
  if (!allowedKinds[role].includes(body.kind)) throw badRequest("That registration type does not apply to your account");
  const number = normaliseRegNumber(body.number);
  try {
    await resubmitAtomic({ userId, kind: body.kind, number, documentKey: body.documentKey });
  } catch (err) {
    if (isUniqueViolation(err)) throw conflict("That registration number is already used by another account", "reg_number_taken");
    mapAppCode(err, {
      already_in_review: () => conflict("Your details are already being reviewed", "already_in_review"),
      already_verified: () => conflict("You are already verified", "already_verified"),
    });
  }
}

export const queue = (status: VerificationStatus, limit: number, offset: number) => listByStatus(status, limit, offset);

export async function decide(
  reviewerId: string,
  submissionId: string,
  decision: Exclude<VerificationStatus, "submitted">,
  reason?: string,
) {
  const sub = await findById(submissionId);
  if (!sub) throw notFound("Submission not found");
  if (!transitions[sub.status].includes(decision)) {
    throw conflict(`Cannot move a ${sub.status} submission to ${decision}`, "invalid_transition");
  }
  try {
    await decideAtomic(reviewerId, sub.id, sub.status, decision, reason ?? null);
  } catch (err) {
    mapAppCode(err, {
      not_found: () => notFound("Submission not found"),
      // Someone else decided it between our read and the write.
      state_changed: () => conflict("This submission was just changed by someone else. Reload it.", "invalid_transition"),
    });
  }
}
