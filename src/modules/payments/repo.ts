import { supabase } from "../../shared/supabase/client.js";
import { likeEscape, toIso, unwrap, unwrapOne, unwrapRows } from "../../shared/supabase/errors.js";

export type PaymentStatus = "initialized" | "pending" | "success" | "failed" | "abandoned" | "held" | "payable" | "withdrawn";

// A row of payment_overview_v: the payment, its checkout and buyer, and its newest status.
export type PaymentRow = {
  id: string;
  checkout_id: string;
  ref: string;
  amount_kobo: number;
  access_code: string | null;
  authorization_url: string | null;
  paid_at: string | null;
  created_at: string;
  buyer_id: string;
  settings_version: number;
  buyer_email: string;
  status: PaymentStatus;
};

export async function findByRef(ref: string): Promise<PaymentRow | null> {
  return unwrap(await supabase.from("payment_overview_v").select("*").eq("ref", ref).maybeSingle<PaymentRow>());
}

// New events only. The table rejects UPDATE and DELETE, and the current status is always the newest row.
export async function addEvent(paymentId: string, status: PaymentStatus, details: Record<string, unknown> = {}) {
  unwrap(await supabase.from("payment_events").insert({ payment_id: paymentId, status, details }));
}

export async function latestStatus(paymentId: string): Promise<PaymentStatus> {
  const row = unwrapOne(await supabase.from("payment_events").select("status").eq("payment_id", paymentId).order("id", { ascending: false }).limit(1).single<{ status: PaymentStatus }>());
  return row.status;
}

export async function timeline(paymentId: string) {
  const rows = unwrap(
    await supabase.from("payment_events").select("status, details, created_at").eq("payment_id", paymentId).order("id", { ascending: true }),
  ) as { status: PaymentStatus; details: Record<string, unknown>; created_at: string }[];
  return rows.map((r) => ({ status: r.status, details: r.details, at: toIso(r.created_at) }));
}

export type OutcomeInput = { status: "success" | "failed" | "abandoned"; amountKobo?: number; currency?: string; paidAt?: string };

// The one place a payment changes state, as one SQL function under a row lock on the payment. Runs the whole
// settlement in a single transaction: status event, order status, stock, wallet credit. Returns the new status.
export async function applyOutcomeAtomic(ref: string, o: OutcomeInput): Promise<PaymentStatus> {
  return unwrap(
    await supabase.rpc("payment_apply_outcome", {
      p_ref: ref, p_status: o.status, p_amount_kobo: o.amountKobo ?? null, p_currency: o.currency ?? null, p_paid_at: o.paidAt ?? null,
    }),
  ) as PaymentStatus;
}

export async function saveAuthorization(paymentId: string, accessCode: string, authorizationUrl: string) {
  unwrap(await supabase.from("payments").update({ access_code: accessCode, authorization_url: authorizationUrl }).eq("id", paymentId));
}

// Payments still open after `olderThan`, oldest first.
export async function listStale(olderThan: Date, limit: number) {
  return unwrap(
    await supabase.from("payment_overview_v").select("ref, status").in("status", ["initialized", "pending"]).lt("created_at", olderThan.toISOString()).order("created_at").limit(limit),
  ) as { ref: string; status: PaymentStatus }[];
}

// withTotal = false skips the exact count, which is a second pass over the whole view. The admin list only needs the newest page.
export async function listForAdmin(f: { q?: string; status?: string }, limit: number, offset: number, withTotal = true) {
  let q = supabase.from("payment_overview_v").select("ref, amount_kobo, paid_at, created_at, status, buyer_email", withTotal ? { count: "exact" } : undefined);
  if (f.q) q = q.ilike("ref", `%${likeEscape(f.q)}%`);
  if (f.status) q = q.eq("status", f.status);
  const res = await q.order("created_at", { ascending: false }).range(offset, offset + limit - 1);
  const rows = unwrapRows(res);
  return { rows, total: withTotal ? (res.count ?? 0) : rows.length };
}

export async function adminDetail(checkoutId: string) {
  const [orders, checkout] = await Promise.all([
    supabase.from("order_details_v").select("id, status, subtotal_kobo, delivery_fee_kobo, needs_prescription, business_name").eq("checkout_id", checkoutId),
    supabase.from("checkouts").select("subtotal_kobo, discount_kobo, buyer_fee_kobo, delivery_kobo, total_kobo, settings_version").eq("id", checkoutId).single(),
  ]);
  return { orders: unwrap(orders), checkout: unwrap(checkout) };
}

// Bookkeeping: held payments whose hold has passed become payable. Returns how many were released.
export async function releaseHoldsAtomic(limit: number): Promise<number> {
  return unwrap(await supabase.rpc("payments_release_holds", { p_limit: limit })) as number;
}
