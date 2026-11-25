import { supabase } from "../../shared/supabase/client.js";
import { likeEscape, unwrap, unwrapRows } from "../../shared/supabase/errors.js";
import type { AdminWithdrawalRow, OutcomeStatus, WithdrawalRow, WithdrawalStatus } from "./types.js";

const COLUMNS =
  "id, wholesaler_id, lagos_day, gross_kobo, fee_kobo, net_kobo, settings_version, bank_account_id, bank_code, bank_name, account_number, account_name, reference, transfer_code, status, failure_reason, created_at, updated_at, completed_at";
const ADMIN_COLUMNS = `${COLUMNS}, email, business_name, entry_count`;

export type CreateParams = {
  wholesalerId: string; day: string; bankAccountId: string; reference: string;
  expectedGrossKobo: number; expectedFeeKobo: number; minNetKobo: number;
};

// Claims the day's matured money, debits the wallet and records the withdrawal, in one SQL function under a lock.
export async function createAtomic(p: CreateParams): Promise<string> {
  return unwrap(
    await supabase.rpc("withdrawal_create", {
      p_wholesaler: p.wholesalerId, p_day: p.day, p_bank_account: p.bankAccountId, p_reference: p.reference,
      p_expected_gross: p.expectedGrossKobo, p_expected_fee: p.expectedFeeKobo, p_min_net: p.minNetKobo,
    }),
  ) as string;
}

// The one place a withdrawal changes state (see withdrawal_apply_outcome). Returns the resulting status.
export async function applyOutcomeAtomic(reference: string, status: OutcomeStatus, transferCode?: string, reason?: string): Promise<WithdrawalStatus> {
  return unwrap(
    await supabase.rpc("withdrawal_apply_outcome", { p_reference: reference, p_status: status, p_transfer_code: transferCode ?? null, p_reason: reason ?? null }),
  ) as WithdrawalStatus;
}

export async function findByReference(reference: string): Promise<WithdrawalRow | null> {
  return unwrap(await supabase.from("withdrawals").select(COLUMNS).eq("reference", reference).maybeSingle<WithdrawalRow>());
}

export async function findById(id: string): Promise<WithdrawalRow | null> {
  return unwrap(await supabase.from("withdrawals").select(COLUMNS).eq("id", id).maybeSingle<WithdrawalRow>());
}

// Scoped by owner, so one wholesaler can never read another's withdrawal.
export async function findOwned(wholesalerId: string, id: string): Promise<WithdrawalRow | null> {
  return unwrap(await supabase.from("withdrawals").select(COLUMNS).eq("id", id).eq("wholesaler_id", wholesalerId).maybeSingle<WithdrawalRow>());
}

export async function listForWholesaler(wholesalerId: string, limit: number, offset: number) {
  const res = await supabase.from("withdrawals").select(COLUMNS, { count: "exact" }).eq("wholesaler_id", wholesalerId).order("created_at", { ascending: false }).range(offset, offset + limit - 1);
  return { rows: unwrapRows(res) as WithdrawalRow[], total: res.count ?? 0 };
}

// Transfers still in flight and older than `olderThan`, oldest first.
export async function listOpenBefore(olderThan: Date, limit: number): Promise<WithdrawalRow[]> {
  return unwrapRows(
    await supabase.from("withdrawals").select(COLUMNS).in("status", ["pending", "processing"]).lt("created_at", olderThan.toISOString()).order("created_at").limit(limit),
  ) as WithdrawalRow[];
}

export async function listForAdmin(f: { q?: string; status?: string }, limit: number, offset: number) {
  let q = supabase.from("withdrawals_admin_v").select(ADMIN_COLUMNS, { count: "exact" });
  if (f.q) q = q.ilike("search_text", `%${likeEscape(f.q.toLowerCase())}%`);
  if (f.status) q = q.eq("status", f.status);
  const res = await q.order("created_at", { ascending: false }).range(offset, offset + limit - 1);
  return { rows: unwrapRows(res) as AdminWithdrawalRow[], total: res.count ?? 0 };
}

export async function findAdmin(id: string): Promise<AdminWithdrawalRow | null> {
  return unwrap(await supabase.from("withdrawals_admin_v").select(ADMIN_COLUMNS).eq("id", id).maybeSingle<AdminWithdrawalRow>());
}

// The sales and adjustments a withdrawal claimed. Ids are fetched in chunks so a busy day cannot make the URL too long.
export async function claimedEntries(withdrawalId: string) {
  const items = unwrapRows(await supabase.from("withdrawal_items").select("ledger_id").eq("withdrawal_id", withdrawalId)) as { ledger_id: number }[];
  const ids = items.map((i) => i.ledger_id).sort((a, b) => a - b);
  const out: { id: number; type: string; amount_kobo: number; ref: string | null; paid_at: string | null; order_id: string | null; buyer_name: string | null }[] = [];
  for (let i = 0; i < ids.length; i += 200) {
    const rows = unwrapRows(
      await supabase.from("wallet_transactions_v").select("id, type, amount_kobo, ref, paid_at, order_id, buyer_name").in("id", ids.slice(i, i + 200)).order("id"),
    ) as typeof out;
    out.push(...rows);
  }
  return out;
}
