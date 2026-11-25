import { supabase } from "../../shared/supabase/client.js";
import { unwrap, unwrapRows } from "../../shared/supabase/errors.js";

export type AuditEntry = {
  actorId: string;
  action: string;
  targetType: string;
  targetId: string;
  details?: Record<string, unknown>;
};

// For audit entries with no database change to commit alongside. Changes that do write data (status, settings,
// verification, categories) write their audit row inside the same SQL function instead.
export async function writeAudit(e: AuditEntry) {
  unwrap(
    await supabase.rpc("write_audit", {
      p_actor: e.actorId, p_action: e.action, p_target_type: e.targetType, p_target_id: e.targetId, p_details: e.details ?? {},
    }),
  );
}

export async function listAudit(limit: number, offset: number) {
  const res = await supabase
    .from("admin_audit_v")
    .select("id, action, target_type, target_id, details, created_at, actor_email", { count: "exact" })
    .order("id", { ascending: false })
    .range(offset, offset + limit - 1);
  return { rows: unwrapRows(res), total: res.count ?? 0 };
}
