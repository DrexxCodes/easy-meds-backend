import { supabase } from "../../shared/supabase/client.js";
import { likeEscape, unwrap, unwrapRows } from "../../shared/supabase/errors.js";

type UserFilter = { role?: string; status?: string; q?: string };

export async function listUsers(f: UserFilter, limit: number, offset: number) {
  let query = supabase
    .from("admin_users_v")
    .select("id, email, full_name, phone, role, admin_role, status, created_at, business_name, slug, verification_status", { count: "exact" });
  if (f.role) query = query.eq("role", f.role);
  if (f.status) query = query.eq("status", f.status);
  if (f.q) query = query.ilike("search_text", `%${likeEscape(f.q.toLowerCase())}%`);
  const res = await query.order("created_at", { ascending: false }).range(offset, offset + limit - 1);
  return { rows: unwrapRows(res), total: res.count ?? 0 };
}

// Status change and its audit row are one SQL function. Returns the status the account had before.
export async function setStatusWithAudit(actorId: string, targetId: string, status: string, reason: string): Promise<string> {
  return unwrap(await supabase.rpc("admin_set_status", { p_actor: actorId, p_target: targetId, p_status: status, p_reason: reason })) as string;
}
