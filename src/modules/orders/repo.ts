import { supabase } from "../../shared/supabase/client.js";
import { unwrap, unwrapRows } from "../../shared/supabase/errors.js";
import type { WholesalerOrdersFilter } from "./schema.js";

export type OrderRow = {
  id: string; buyer_id: string; wholesaler_id: string; status: string; subtotal_kobo: number; delivery_fee_kobo: number; needs_prescription: boolean; created_at: string;
  business_name: string; store_slug: string; ref: string; payment_id: string; payment_status: string;
  total_kobo: number; buyer_fee_kobo: number; checkout_subtotal_kobo: number; checkout_delivery_kobo: number;
  delivery_address: string; delivery_city: string; delivery_phone: string; buyer_name: string; buyer_phone: string;
  checkout_discount_kobo: number; coins_redeemed: number; coins_earned: number;
  checkout_free_delivery: boolean; checkout_delivery_waived_kobo: number;
  items: { productId: string; name: string; packDescription: string | null; unitPriceKobo: number; quantity: number; lineTotalKobo: number; note: string | null }[];
};

// One order for an admin, whatever its state, with the buyer's email (the view has the name and phone only).
export async function findForAdmin(id: string) {
  const row = unwrap(await orders().select("*").eq("id", id).maybeSingle<OrderRow>());
  if (!row) return null;
  const buyer = unwrap(await supabase.from("users").select("email").eq("id", row.buyer_id).maybeSingle<{ email: string }>());
  return { row, buyerEmail: buyer?.email ?? null };
}

const SELLER_VISIBLE = ["paid", "dispatched", "delivered"];
const orders = () => supabase.from("order_details_v");

// How many orders a list has. A first page that is not full is the whole list, so it costs nothing. Past that, the count runs
// on the orders table with its index and no joins. Counting on order_details_v would join the items and the payment of every
// row it counts.
async function totalOf(rowsOnPage: number, limit: number, offset: number, count: () => PromiseLike<{ count: number | null; error: { message: string } | null }>) {
  if (offset === 0 && rowsOnPage < limit) return rowsOnPage;
  const res = await count();
  if (res.error) throw new Error(res.error.message);
  return res.count ?? 0;
}

export async function listForBuyer(buyerId: string, limit: number, offset: number) {
  const rows = unwrapRows(await orders().select("*").eq("buyer_id", buyerId).order("created_at", { ascending: false }).range(offset, offset + limit - 1)) as OrderRow[];
  const total = await totalOf(rows.length, limit, offset, () => supabase.from("orders").select("id", { count: "exact", head: true }).eq("buyer_id", buyerId));
  return { rows, total };
}

export async function findForBuyer(buyerId: string, id: string) {
  return unwrap(await orders().select("*").eq("id", id).eq("buyer_id", buyerId).maybeSingle<OrderRow>());
}

// Wholesalers only ever see orders that have been paid.
export async function listForWholesaler(wholesalerId: string, limit: number, offset: number) {
  const rows = unwrapRows(
    await orders().select("*").eq("wholesaler_id", wholesalerId).in("status", SELLER_VISIBLE).order("created_at", { ascending: false }).range(offset, offset + limit - 1),
  ) as OrderRow[];
  const total = await totalOf(rows.length, limit, offset, () =>
    supabase.from("orders").select("id", { count: "exact", head: true }).eq("wholesaler_id", wholesalerId).in("status", SELLER_VISIBLE),
  );
  return { rows, total };
}

// The same list with filters, in one SQL function: a page of whole order_details_v rows and the total the filters match.
// The seller's own drug only (anything else is not_found, which the service turns into a 404).
export async function pageForWholesaler(wholesalerId: string, f: WholesalerOrdersFilter, limit: number, offset: number) {
  const res = unwrap(
    await supabase.rpc("wholesaler_orders_page", {
      p_wholesaler: wholesalerId,
      p_status: f.status ?? null,
      p_from: f.from ?? null,
      p_to: f.to ?? null,
      p_q: f.q ?? null,
      p_product: f.product ?? null,
      p_limit: limit,
      p_offset: offset,
    }),
  ) as { total: number; rows: OrderRow[] };
  return { rows: res.rows, total: Number(res.total) };
}

// The drugs the seller has paid orders on, for the product filter.
export async function orderedProducts(wholesalerId: string): Promise<{ id: string; name: string }[]> {
  return unwrap(await supabase.rpc("wholesaler_ordered_products", { p_wholesaler: wholesalerId })) as { id: string; name: string }[];
}

// Orders waiting to be dispatched, for the badge in the seller's menu. Reads only the partial index over paid orders, so it
// costs the number of orders waiting, not the size of the seller's history.
export async function countToDispatch(wholesalerId: string): Promise<number> {
  const res = await supabase.from("orders").select("id", { count: "exact", head: true }).eq("wholesaler_id", wholesalerId).eq("status", "paid");
  if (res.error) throw new Error(res.error.message);
  return res.count ?? 0;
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
