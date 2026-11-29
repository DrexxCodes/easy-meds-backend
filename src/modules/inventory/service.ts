import { assetUrl } from "../../shared/storage/product-images.js";
import { toIso } from "../../shared/supabase/errors.js";
import { inventoryError } from "./errors.js";
import { adjustStock, detail, EXPORT_LIMIT, listInventory, setPrices } from "./repo.js";
import type { InventoryFilter, PricesBody, StockBody } from "./schema.js";
import type { InventoryDetailRaw, InventoryItemRaw } from "./types.js";

// imageKey becomes a URL. Everything else is passed on as the SQL function made it.
const withImage = <T extends { imageKey: string | null }>({ imageKey, ...rest }: T) => ({ ...rest, imageUrl: imageKey ? assetUrl(imageKey) : null });

export async function inventoryPage(wholesalerId: string, f: InventoryFilter, page: number, pageSize: number) {
  const r = await listInventory(wholesalerId, f, pageSize, (page - 1) * pageSize);
  return { total: r.total, totals: r.totals, items: r.items.map((i: InventoryItemRaw) => withImage(i)), page, pageSize };
}

// Every match of the filters, up to EXPORT_LIMIT, for the PDF. `truncated` tells the report to say it is partial.
export async function inventoryExport(wholesalerId: string, f: InventoryFilter) {
  const r = await listInventory(wholesalerId, f, EXPORT_LIMIT, 0);
  return { total: r.total, totals: r.totals, items: r.items.map((i: InventoryItemRaw) => withImage(i)), truncated: r.total > r.items.length };
}

export async function inventoryItem(wholesalerId: string, productId: string) {
  let raw: InventoryDetailRaw;
  try {
    raw = await detail(wholesalerId, productId);
  } catch (err) {
    inventoryError(err);
  }
  return {
    ...withImage(raw),
    stockMovements: raw.stockMovements.map((m) => ({ ...m, at: toIso(m.at) })),
    priceChanges: raw.priceChanges.map((c) => ({ ...c, at: toIso(c.at) })),
  };
}

export async function changeStock(wholesalerId: string, productId: string, body: StockBody) {
  try {
    return await adjustStock(wholesalerId, productId, body);
  } catch (err) {
    return inventoryError(err);
  }
}

export async function changePrices(wholesalerId: string, productId: string, body: PricesBody) {
  try {
    return await setPrices(wholesalerId, productId, body);
  } catch (err) {
    return inventoryError(err);
  }
}
