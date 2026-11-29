import { z } from "zod";
import { plainText } from "../../shared/security/plain-text.js";
import { pageQuery } from "../../shared/validation/parse.js";

export const SORTS = ["recent", "name", "stock_asc", "stock_desc", "price_desc", "profit_desc", "sold_desc", "expiry_asc"] as const;

// The filters of the inventory screen. Every one is optional. from and to are Lagos days that limit which paid orders count
// towards the sales figures.
const filters = {
  q: z.string().trim().max(100).optional(),
  category: z.uuid().optional(),
  status: z.enum(["draft", "active"]).optional(),
  level: z.enum(["in", "low", "out"]).optional(),
  expiry: z.enum(["expired", "soon", "ok"]).optional(),
  from: z.iso.date().optional(),
  to: z.iso.date().optional(),
  sort: z.enum(SORTS).default("recent"),
};

export const inventoryQuery = pageQuery.extend(filters);
export type InventoryQuery = z.infer<typeof inventoryQuery>;

// The export has no page: it takes every match, up to the cap.
export const inventoryExportQuery = z.object(filters);
export type InventoryFilter = z.infer<typeof inventoryExportQuery>;

// add: the quantity is added to what is left (a negative number removes units). set: the quantity is the new total.
export const stockBody = z.object({
  mode: z.enum(["add", "set"]),
  quantity: z.number().int().min(-10_000_000).max(10_000_000),
  note: plainText(200).nullable().optional(),
});
export type StockBody = z.infer<typeof stockBody>;

// At least one of the two prices. Naira are typed in the app and arrive as kobo.
export const pricesBody = z
  .object({
    priceKobo: z.number().int().min(100).max(10_000_000_000).optional(),
    costKobo: z.number().int().min(1).max(10_000_000_000).optional(),
    note: plainText(200).nullable().optional(),
  })
  .refine((b) => b.priceKobo !== undefined || b.costKobo !== undefined, { message: "Enter a selling price or a cost price", path: ["priceKobo"] });
export type PricesBody = z.infer<typeof pricesBody>;
