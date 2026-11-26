import { supabase } from "../../shared/supabase/client.js";
import { unwrap, unwrapRows } from "../../shared/supabase/errors.js";

export type OrderRow = {
  id: string; status: string; subtotal_kobo: number; delivery_fee_kobo: number; needs_prescription: boolean; created_at: string;
  business_name: string; store_slug: string; ref: string; payment_id: string; payment_status: string;
  total_kobo: number; buyer_fee_kobo: number; checkout_subtotal_kobo: number; checkout_delivery_kobo: number;
  delivery_address: string; delivery_city: string; delivery_phone: string; buyer_name: string; buyer_phone: string;
  checkout_discount_kobo: number; coins_redeemed: number; coins_earned: number;
  items: { productId: string; name: string; packDescription: string | null; unitPriceKobo: number; quantity: number; lineTotalKobo: number }[];
};

const SELLER_VISIBLE = ["paid", "dispatched", "delivered"];
const orders = () => supabase.from("order_details_v");

export async function listForBuyer(buyerId: string, limit: number, offset: number) {
  const res = await orders().select("*", { count: "exact" }).eq("buyer_id", buyerId).order("created_at", { ascending: false }).range(offset, offset + limit - 1);
  return { rows: unwrapRows(res) as OrderRow[], total: res.count ?? 0 };
}

export async function findForBuyer(buyerId: string, id: string) {
  return unwrap(await orders().select("*").eq("id", id).eq("buyer_id", buyerId).maybeSingle<OrderRow>());
}

// Wholesalers only ever see orders that have been paid.
export async function listForWholesaler(wholesalerId: string, limit: number, offset: number) {
  const res = await orders().select("*", { count: "exact" }).eq("wholesaler_id", wholesalerId).in("status", SELLER_VISIBLE)
    .order("created_at", { ascending: false }).range(offset, offset + limit - 1);
  return { rows: unwrapRows(res) as OrderRow[], total: res.count ?? 0 };
}

export async function findForWholesaler(wholesalerId: string, id: string) {
  return unwrap(await orders().select("*").eq("id", id).eq("wholesaler_id", wholesalerId).in("status", SELLER_VISIBLE).maybeSingle<OrderRow>());
}

// Compare and set: only moves the order if it is still in `from`, and only for the wholesaler who owns it.
export async function advanceStatus(wholesalerId: string, id: string, from: string, to: string): Promise<boolean> {
  const rows = unwrapRows(
    await supabase.from("orders").update({ status: to, updated_at: new Date().toISOString() }).eq("id", id).eq("wholesaler_id", wholesalerId).eq("status", from).select("id"),
  );
  return rows.length === 1;
}
