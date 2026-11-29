import { supabase } from "../../shared/supabase/client.js";
import { unwrap } from "../../shared/supabase/errors.js";
import type { InventoryFilter, PricesBody, StockBody } from "./schema.js";
import type { InventoryDetailRaw, InventoryListRaw } from "./types.js";

// Most rows one export carries. The SQL function caps it too.
export const EXPORT_LIMIT = 1000;

export async function listInventory(wholesalerId: string, f: InventoryFilter, limit: number, offset: number): Promise<InventoryListRaw> {
  return unwrap(
    await supabase.rpc("inventory_list", {
      p_wholesaler: wholesalerId,
      p_q: f.q || null,
      p_category: f.category ?? null,
      p_status: f.status ?? null,
      p_level: f.level ?? null,
      p_expiry: f.expiry ?? null,
      p_from: f.from ?? null,
      p_to: f.to ?? null,
      p_sort: f.sort,
      p_limit: limit,
      p_offset: offset,
    }),
  ) as InventoryListRaw;
}

// Raises not_found for a drug that is not the seller's or is archived.
export async function detail(wholesalerId: string, productId: string): Promise<InventoryDetailRaw> {
  return unwrap(await supabase.rpc("inventory_detail", { p_wholesaler: wholesalerId, p_product: productId, p_limit: 200 })) as InventoryDetailRaw;
}

export async function adjustStock(wholesalerId: string, productId: string, b: StockBody): Promise<{ before: number; stock: number }> {
  return unwrap(
    await supabase.rpc("inventory_adjust_stock", { p_wholesaler: wholesalerId, p_product: productId, p_mode: b.mode, p_quantity: b.quantity, p_note: b.note ?? null }),
  ) as { before: number; stock: number };
}

export async function setPrices(wholesalerId: string, productId: string, b: PricesBody): Promise<{ priceKobo: number; costKobo: number | null }> {
  return unwrap(
    await supabase.rpc("inventory_set_prices", {
      p_wholesaler: wholesalerId,
      p_product: productId,
      p_price_kobo: b.priceKobo ?? null,
      p_cost_kobo: b.costKobo ?? null,
      p_note: b.note ?? null,
    }),
  ) as { priceKobo: number; costKobo: number | null };
}
