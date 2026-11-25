import { supabase } from "../../shared/supabase/client.js";
import { unwrap, unwrapRows } from "../../shared/supabase/errors.js";
import type { WalletDayRow, WalletSummaryRow, WalletTransactionRow } from "./types.js";

const DAY_COLUMNS = "lagos_day, accrued_kobo, available_kobo, pending_kobo, withdrawing_kobo, withdrawn_kobo, matures_at, status";

// A wholesaler with no sales yet has no row, and the service turns that into zeros.
export async function summaryFor(wholesalerId: string): Promise<WalletSummaryRow | null> {
  return unwrap(
    await supabase
      .from("wallet_summary_v")
      .select("accrued_kobo, pending_kobo, available_kobo, withdrawing_kobo, withdrawn_kobo, next_matures_at")
      .eq("wholesaler_id", wholesalerId)
      .maybeSingle<WalletSummaryRow>(),
  );
}

// Days from `start` up to but not including `end` (YYYY-MM-DD), newest first.
export async function daysBetween(wholesalerId: string, start: string, end: string): Promise<WalletDayRow[]> {
  return unwrapRows(
    await supabase.from("wallet_days_v").select(DAY_COLUMNS).eq("wholesaler_id", wholesalerId).gte("lagos_day", start).lt("lagos_day", end).order("lagos_day", { ascending: false }),
  ) as WalletDayRow[];
}

export async function dayFor(wholesalerId: string, day: string): Promise<WalletDayRow | null> {
  return unwrap(await supabase.from("wallet_days_v").select(DAY_COLUMNS).eq("wholesaler_id", wholesalerId).eq("lagos_day", day).maybeSingle<WalletDayRow>());
}

export async function transactionsFor(wholesalerId: string, day: string): Promise<WalletTransactionRow[]> {
  return unwrapRows(
    await supabase
      .from("wallet_transactions_v")
      .select("id, type, amount_kobo, matured, hold_until, withdrawal_status, created_at, ref, paid_at, order_id, order_status, buyer_name, item_count")
      .eq("wholesaler_id", wholesalerId)
      .eq("lagos_day", day)
      .order("id", { ascending: true }),
  ) as WalletTransactionRow[];
}
