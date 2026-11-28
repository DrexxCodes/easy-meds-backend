import { supabase } from "../../shared/supabase/client.js";
import { DbError, unwrap, unwrapOne, unwrapRows } from "../../shared/supabase/errors.js";
import type { BalanceRow, HistoryRow, SummaryRow, TierRow } from "./types.js";

const TIER_COLUMNS = "id, percent_bps, coins_required, active, created_at, updated_at";

export async function activeTiers(): Promise<TierRow[]> {
  return unwrapRows(await supabase.from("discount_tiers").select(TIER_COLUMNS).eq("active", true).order("coins_required")) as TierRow[];
}

export async function allTiers(): Promise<TierRow[]> {
  return unwrapRows(await supabase.from("discount_tiers").select(TIER_COLUMNS).order("active", { ascending: false }).order("coins_required")) as TierRow[];
}

// A buyer who has never had a coin has no row, and the service turns that into zeros.
export async function balanceFor(userId: string): Promise<BalanceRow | null> {
  return unwrap(await supabase.from("loyalty_balances_v").select("balance, earned, spent").eq("user_id", userId).maybeSingle<BalanceRow>());
}

export async function historyFor(userId: string, limit: number, offset: number) {
  const res = await supabase
    .from("loyalty_history_v")
    .select("id, type, coins, reason, created_at, ref", { count: "exact" })
    .eq("user_id", userId)
    .order("id", { ascending: false })
    .range(offset, offset + limit - 1);
  return { rows: unwrapRows(res) as HistoryRow[], total: res.count ?? 0 };
}

// How many buyers hold at least this many coins right now (the ones free delivery applies to today).
export async function holdersWithAtLeast(coins: number): Promise<number> {
  const res = await supabase.from("loyalty_balances_v").select("user_id", { count: "exact", head: true }).gte("balance", coins);
  if (res.error) throw new DbError(res.error);
  return res.count ?? 0;
}

export async function summary(): Promise<SummaryRow> {
  return unwrapOne(await supabase.from("loyalty_summary_v").select("*").single<SummaryRow>());
}

// Tier changes and their audit entry commit together inside the SQL function.
export async function createTierRow(actorId: string, percentBps: number, coinsRequired: number, audit: Record<string, unknown>): Promise<string> {
  return unwrap(await supabase.rpc("tier_create", { p_actor: actorId, p_percent_bps: percentBps, p_coins: coinsRequired, p_audit: audit })) as string;
}

export async function updateTierRow(
  actorId: string, id: string, patch: { percentBps?: number; coinsRequired?: number; active?: boolean }, audit: Record<string, unknown>,
) {
  unwrap(
    await supabase.rpc("tier_update", {
      p_actor: actorId, p_id: id, p_percent_bps: patch.percentBps ?? null, p_coins: patch.coinsRequired ?? null, p_active: patch.active ?? null, p_audit: audit,
    }),
  );
}

export type ReversalResult = { reversedCoins: number; shortfallCoins: number; returnedCoins: number };

export async function reverseCheckoutCoins(actorId: string, ref: string, reason: string, returnRedeemed: boolean): Promise<ReversalResult> {
  return unwrap(
    await supabase.rpc("loyalty_reverse_checkout", { p_actor: actorId, p_ref: ref, p_reason: reason, p_return_redeemed: returnRedeemed }),
  ) as ReversalResult;
}
