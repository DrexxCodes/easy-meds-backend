import { MAX_SUPPORTING_DOCUMENTS } from "../../config/constants.js";
import { badRequest, conflict, forbidden, notFound } from "../../shared/errors/app-error.js";
import type { UserRole } from "../../shared/permissions/roles.js";
import { mapAppCode } from "../../shared/supabase/errors.js";
import { documentKeyPrefix, removeDocumentFile, signedDocumentUrl } from "../../shared/storage/verification-documents.js";
import { checkSellerDocument, getOperatingAs } from "../wholesalers/account-type.js";
import { addDocumentAtomic, decideAtomic, deleteRemovable, documentsForUser, findById, listByStatus } from "./repo.js";
import type { DocumentDto, DocumentKind, VerificationRow, VerificationStatus } from "./types.js";

// Which decisions are legal from each state. Rejected and revoked end the review: the user uploads a new document.
const transitions: Record<VerificationStatus, VerificationStatus[]> = {
  submitted: ["under_review", "verified", "rejected"],
  under_review: ["verified", "rejected"],
  verified: ["revoked"],
  rejected: [],
  revoked: [],
};

const toDto = (r: VerificationRow): DocumentDto => ({
  id: r.id, kind: r.kind as DocumentKind, name: r.name ?? "", status: r.status, reason: r.reason, createdAt: r.created_at,
});

// The licence (Premises or Practice) and the CAC certificate are one slot each, so only the newest of each slot counts:
// an older rejected one that was replaced is history. Other documents each stand on their own.
const slotOf = (kind: string) => (kind === "premises" || kind === "practice" ? "licence" : kind === "cac" ? "cac" : null);

export async function getMine(userId: string): Promise<DocumentDto[]> {
  const rows = await documentsForUser(userId);
  const seen = new Set<string>();
  return rows
    .filter((r) => {
      const slot = slotOf(r.kind);
      if (!slot) return true;
      if (seen.has(slot)) return false;
      seen.add(slot);
      return true;
    })
    .map(toDto);
}

export async function addDocument(userId: string, role: UserRole, body: { kind: DocumentKind; name: string; documentKey: string }): Promise<string> {
  // The file must be one this user was handed an upload link for.
  if (!body.documentKey.startsWith(documentKeyPrefix(userId)) || body.documentKey.includes("..")) throw badRequest("That file is not yours to attach");
  // A seller uploads the licence that matches how they operate (a business a Premises Licence, an individual a Practice Licence). Buyers choose freely.
  if (role === "wholesaler") {
    const refused = checkSellerDocument(await getOperatingAs(userId), body.kind);
    if (refused) throw refused;
  }
  try {
    return await addDocumentAtomic(userId, body.kind, body.name, body.documentKey);
  } catch (err) {
    mapAppCode(err, {
      already_in_review: () => conflict("That document is already being reviewed", "already_in_review"),
      already_verified: () => conflict("That document is already verified", "already_verified"),
      too_many_documents: () => conflict(`You can add up to ${MAX_SUPPORTING_DOCUMENTS} supporting documents.`, "too_many_documents"),
    });
  }
}

export async function removeDocument(userId: string, id: string) {
  const row = await findById(id);
  if (!row || row.user_id !== userId || !(await deleteRemovable(id, userId))) throw notFound("Document not found");
  if (row.document_key) await removeDocumentFile(row.document_key);
}

// The owner's own link to a file.
export async function ownerFileUrl(userId: string, id: string): Promise<string> {
  const row = await findById(id);
  if (!row || !row.document_key) throw notFound("Document not found");
  if (row.user_id !== userId) throw forbidden();
  return signedDocumentUrl(row.document_key);
}

// A reviewer's link to a file (the route checks the verification.review permission).
export async function reviewerFileUrl(id: string): Promise<string> {
  const row = await findById(id);
  if (!row || !row.document_key) throw notFound("There is no file for this submission");
  return signedDocumentUrl(row.document_key);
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
