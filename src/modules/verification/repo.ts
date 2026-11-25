import { supabase } from "../../shared/supabase/client.js";
import { unwrap, unwrapRows } from "../../shared/supabase/errors.js";
import type { VerificationKind, VerificationRow, VerificationStatus } from "./types.js";

export async function latestForUser(userId: string): Promise<VerificationRow | null> {
  return unwrap(
    await supabase.from("verification_submissions").select("*").eq("user_id", userId).order("created_at", { ascending: false }).limit(1).maybeSingle<VerificationRow>(),
  );
}

export async function findById(id: string): Promise<VerificationRow | null> {
  return unwrap(await supabase.from("verification_submissions").select("*").eq("id", id).maybeSingle<VerificationRow>());
}

// One transaction: checks nothing is already in review, keeps the profile number in step, adds the submission.
export async function resubmitAtomic(s: { userId: string; kind: VerificationKind; number: string; documentKey?: string }) {
  unwrap(await supabase.rpc("verification_resubmit", { p_user: s.userId, p_kind: s.kind, p_number: s.number, p_document_key: s.documentKey ?? null }));
}

// One transaction: moves the submission (only if it is still in `expected`), updates the account status and writes the audit row.
export async function decideAtomic(reviewerId: string, id: string, expected: VerificationStatus, decision: VerificationStatus, reason: string | null) {
  unwrap(await supabase.rpc("verification_decide", { p_reviewer: reviewerId, p_id: id, p_expected: expected, p_decision: decision, p_reason: reason }));
}

export async function listByStatus(status: VerificationStatus, limit: number, offset: number) {
  const res = await supabase
    .from("verification_queue_v")
    .select("id, user_id, kind, number, document_key, status, reason, created_at, email, full_name, phone, role, business_name, slug", { count: "exact" })
    .eq("status", status)
    .order("created_at", { ascending: true })
    .range(offset, offset + limit - 1);
  return { rows: unwrapRows(res), total: res.count ?? 0 };
}
