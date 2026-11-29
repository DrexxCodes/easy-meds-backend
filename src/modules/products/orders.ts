import { notFound } from "../../shared/errors/app-error.js";
import { supabase } from "../../shared/supabase/client.js";
import { mapAppCode, unwrap } from "../../shared/supabase/errors.js";
import type { ProductOrdersFilter } from "./schema.js";

export type ProductOrderRow = {
  orderId: string;
  ref: string | null;
  createdAt: string;
  status: "paid" | "dispatched" | "delivered";
  buyerName: string;
  quantity: number;
  unitPriceKobo: number;
  lineTotalKobo: number;
  // The buyer left a note on this item. Read it by opening the order.
  hasNote: boolean;
};

export type ProductOrders = {
  total: number;
  totals: { orders: number; units: number; revenueKobo: number; buyers: number };
  rows: ProductOrderRow[];
};

// Most rows one export carries. The SQL function caps it too. A bigger report is a sign to narrow the dates.
export const EXPORT_LIMIT = 1000;

async function fetchOrders(wholesalerId: string, productId: string, f: ProductOrdersFilter, limit: number, offset: number): Promise<ProductOrders> {
  try {
    return unwrap(
      await supabase.rpc("wholesaler_product_orders", {
        p_wholesaler: wholesalerId,
        p_product: productId,
        p_status: f.status ?? null,
        p_from: f.from ?? null,
        p_to: f.to ?? null,
        p_q: f.q ?? null,
        p_limit: limit,
        p_offset: offset,
      }),
    ) as ProductOrders;
  } catch (err) {
    return mapAppCode(err, { not_found: () => notFound("Product not found") });
  }
}

// One page of the orders on a drug, with the totals of everything the filters match.
export async function productOrders(wholesalerId: string, productId: string, f: ProductOrdersFilter, page: number, pageSize: number) {
  const r = await fetchOrders(wholesalerId, productId, f, pageSize, (page - 1) * pageSize);
  return { ...r, page, pageSize };
}

// Everything the filters match, up to EXPORT_LIMIT rows, for the PDF. `truncated` tells the report to say it is partial.
export async function exportProductOrders(wholesalerId: string, productId: string, f: ProductOrdersFilter) {
  const r = await fetchOrders(wholesalerId, productId, f, EXPORT_LIMIT, 0);
  return { ...r, truncated: r.total > r.rows.length };
}
