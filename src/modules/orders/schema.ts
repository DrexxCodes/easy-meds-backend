import { z } from "zod";
import { pageQuery } from "../../shared/validation/parse.js";

// The seller's order list. Dates are Lagos days. Every filter is optional, and with none the list is the plain newest first one.
export const wholesalerOrdersQuery = pageQuery.extend({
  status: z.enum(["paid", "dispatched", "delivered"]).optional(),
  from: z.iso.date().optional(),
  to: z.iso.date().optional(),
  // Matches the buyer, the reference, the delivery address, city and phone, and the names of the items.
  q: z.string().trim().max(60).optional(),
  product: z.uuid().optional(),
});
export type WholesalerOrdersQuery = z.infer<typeof wholesalerOrdersQuery>;
export type WholesalerOrdersFilter = Pick<WholesalerOrdersQuery, "status" | "from" | "to" | "q" | "product">;

// True when no filter is set, so the cheap unfiltered list can answer.
export const isUnfiltered = (f: WholesalerOrdersFilter) => !f.status && !f.from && !f.to && !f.q && !f.product;
