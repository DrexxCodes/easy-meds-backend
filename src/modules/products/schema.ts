import { z } from "zod";
import { IMAGE_TYPES, MAX_IMAGE_BYTES } from "../../shared/storage/product-images.js";
import { plainText } from "../../shared/security/plain-text.js";
import { pageQuery } from "../../shared/validation/parse.js";

const fields = {
  name: plainText(150, 2),
  genericName: plainText(150).nullable(),
  description: plainText(2000).nullable(),
  packDescription: plainText(150).nullable(),
  categoryId: z.uuid(),
  priceKobo: z.number().int().min(100).max(10_000_000_000),
  // What the drug cost the seller. Never shown to buyers.
  costPriceKobo: z.number().int().min(1).max(10_000_000_000),
  stock: z.number().int().min(0).max(10_000_000),
  expiryDate: z.iso.date(),
  drugClass: z.enum(["otc", "prescription", "controlled"]),
  status: z.enum(["draft", "active"]),
  imageKeys: z.array(z.string().max(300)).max(5),
};

export const createProductBody = z.object({
  name: fields.name,
  priceKobo: fields.priceKobo,
  costPriceKobo: fields.costPriceKobo,
  // The opening stock. After this it changes only from the inventory screen, so every change is in the audit trail.
  stock: fields.stock,
  expiryDate: fields.expiryDate,
  genericName: fields.genericName.optional(),
  description: fields.description.optional(),
  packDescription: fields.packDescription.optional(),
  // Required: a drug is sold in one of the categories the super admin maintains.
  categoryId: fields.categoryId,
  drugClass: fields.drugClass.default("otc"),
  status: fields.status.default("draft"),
  imageKeys: fields.imageKeys.default([]),
});
export type CreateProductBody = z.infer<typeof createProductBody>;

// Stock, selling price and cost price are not editable here. They change from the inventory screen, which audits every change.
export const updateProductBody = z.object(fields).omit({ stock: true, priceKobo: true, costPriceKobo: true }).partial();
export type UpdateProductBody = z.infer<typeof updateProductBody>;

export const ownListQuery = pageQuery.extend({
  status: z.enum(["draft", "active", "archived"]).optional(),
  q: z.string().trim().max(100).optional(),
});

// The orders on one of the seller's own drugs. Dates are Lagos days.
export const productOrdersQuery = pageQuery.extend({
  status: z.enum(["paid", "dispatched", "delivered"]).optional(),
  from: z.iso.date().optional(),
  to: z.iso.date().optional(),
  q: z.string().trim().max(60).optional(),
});
export type ProductOrdersFilter = Pick<z.infer<typeof productOrdersQuery>, "status" | "from" | "to" | "q">;

export const uploadBody = z.object({
  contentType: z.enum(IMAGE_TYPES),
  size: z.number().int().min(1).max(MAX_IMAGE_BYTES),
});
