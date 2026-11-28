import { supabase } from "../../shared/supabase/client.js";
import { unwrap, unwrapRows } from "../../shared/supabase/errors.js";
import { DbError } from "../../shared/supabase/errors.js";
import type { ReportStatus } from "./rules.js";

export type AdminReportRow = {
  id: string; reporter_id: string; target_type: string; target_id: string; subject_id: string | null; reason: string; details: string;
  status: ReportStatus; admin_note: string | null; action_taken: string | null; handled_by: string | null; handled_at: string | null;
  created_at: string; updated_at: string; reporter_name: string; reporter_role: string; subject_name: string | null;
  subject_role: string | null; subject_status: string | null; subject_report_count: number;
};
export type MineRow = { id: string; target_type: string; target_id: string; reason: string; status: ReportStatus; created_at: string; closed: boolean };

export async function createAtomic(reporterId: string, targetType: string, targetId: string, reason: string, details: string): Promise<string> {
  return unwrap(await supabase.rpc("report_create", { p_reporter: reporterId, p_target_type: targetType, p_target_id: targetId, p_reason: reason, p_details: details })) as string;
}

export async function updateAtomic(actor: string, id: string, status: string, note: string | null, action: string | null, reopen: boolean): Promise<void> {
  unwrap(await supabase.rpc("report_update", { p_actor: actor, p_id: id, p_status: status, p_note: note, p_action: action, p_reopen: reopen }));
}

export async function mine(userId: string, limit: number, offset: number) {
  const res = await supabase.from("buyer_reports_v").select("*", { count: "exact" }).eq("reporter_id", userId).order("created_at", { ascending: false }).range(offset, offset + limit - 1);
  return { rows: unwrapRows(res) as MineRow[], total: res.count ?? 0 };
}

export async function queue(status: ReportStatus | undefined, limit: number, offset: number) {
  let q = supabase.from("admin_reports_v").select("*", { count: "exact" });
  if (status) q = q.eq("status", status);
  const res = await q.order("created_at", { ascending: false }).range(offset, offset + limit - 1);
  return { rows: unwrapRows(res) as AdminReportRow[], total: res.count ?? 0 };
}

export async function one(id: string): Promise<AdminReportRow | null> {
  return unwrap(await supabase.from("admin_reports_v").select("*").eq("id", id).maybeSingle<AdminReportRow>());
}

// How many reports sit in each state, for the badges on the queue's tabs.
export async function statusCounts(): Promise<Record<ReportStatus, number>> {
  const out: Record<ReportStatus, number> = { open: 0, reviewing: 0, resolved: 0, dismissed: 0 };
  await Promise.all(
    (Object.keys(out) as ReportStatus[]).map(async (s) => {
      const res = await supabase.from("reports").select("id", { count: "exact", head: true }).eq("status", s);
      if (res.error) throw new DbError(res.error);
      out[s] = res.count ?? 0;
    }),
  );
  return out;
}
