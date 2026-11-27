import { supabase } from "../../shared/supabase/client.js";
import { unwrap, unwrapRows } from "../../shared/supabase/errors.js";
import type { VerificationKind, VerificationRow, VerificationStatus } from "./types.js";

export async function findById(id: string): Promise<VerificationRow | null> {
  return unwrap(await supabase.from("verification_submissions").select("*").eq("id", id).maybeSingle<VerificationRow>());
}

// Documents only: old number-only submissions have no name and stay with the reviewers.
export async function documentsForUser(userId: string): Promise<VerificationRow[]> {
  return unwrapRows(
    await supabase.from("verification_submissions").select("*").eq("user_id", userId).not("name", "is", null).order("created_at", { ascending: false }),
  );
}

// One transaction: checks the rules for that kind of document and adds it.
export async function addDocumentAtomic(userId: string, kind: VerificationKind, name: string, documentKey: string): Promise<string> {
  return unwrap(await supabase.rpc("verification_add_document", { p_user: userId, p_kind: kind, p_name: name, p_document_key: documentKey })) as string;
}

// Only the owner's own rejected or revoked supporting document can be removed.
export async function deleteRemovable(id: string, userId: string): Promise<boolean> {
  const rows = unwrapRows(
    await supabase.from("verification_submissions").delete().eq("id", id).eq("user_id", userId).eq("kind", "other").in("status", ["rejected", "revoked"]).select("id"),
  );
  return rows.length > 0;
}

// One transaction: moves the submission (only if it is still in `expected`), updates the account status and writes the audit row.
export async function decideAtomic(reviewerId: string, id: string, expected: VerificationStatus, decision: VerificationStatus, reason: string | null) {
  unwrap(await supabase.rpc("verification_decide", { p_reviewer: reviewerId, p_id: id, p_expected: expected, p_decision: decision, p_reason: reason }));
}

export async function listByStatus(status: VerificationStatus, limit: number, offset: number) {
  const res = await supabase
    .from("verification_queue_v")
    .select("id, user_id, kind, number, name, document_key, gates_account, status, reason, created_at, email, full_name, phone, role, business_name, slug, profession, profession_other", { count: "exact" })
    .eq("status", status)
    .order("created_at", { ascending: true })
    .range(offset, offset + limit - 1);
  return { rows: unwrapRows(res), total: res.count ?? 0 };
}
