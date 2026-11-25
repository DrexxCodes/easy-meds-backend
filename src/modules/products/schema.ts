import { z } from "zod";
import { IMAGE_TYPES, MAX_IMAGE_BYTES } from "../../shared/storage/product-images.js";
import { plainText } from "../../shared/security/plain-text.js";
import { pageQuery } from "../../shared/validation/parse.js";

const fields = {
  name: plainText(150, 2),
  genericName: plainText(150).nullable(),
  description: plainText(2000).nullable(),
  packDescription: plainText(150).nullable(),
  categoryId: z.uuid().nullable(),
  priceKobo: z.number().int().min(100).max(10_000_000_000),
  stock: z.number().int().min(0).max(10_000_000),
  expiryDate: z.iso.date(),
  drugClass: z.enum(["otc", "prescription", "controlled"]),
  eligibleForPoints: z.boolean(),
  status: z.enum(["draft", "active"]),
  imageKeys: z.array(z.string().max(300)).max(5),
};

export const createProductBody = z.object({
  name: fields.name,
  priceKobo: fields.priceKobo,
  stock: fields.stock,
  expiryDate: fields.expiryDate,
  genericName: fields.genericName.optional(),
  description: fields.description.optional(),
  packDescription: fields.packDescription.optional(),
  categoryId: fields.categoryId.optional(),
  drugClass: fields.drugClass.default("otc"),
  eligibleForPoints: fields.eligibleForPoints.default(true),
  status: fields.status.default("draft"),
  imageKeys: fields.imageKeys.default([]),
});
export type CreateProductBody = z.infer<typeof createProductBody>;

export const updateProductBody = z.object(fields).partial();
export type UpdateProductBody = z.infer<typeof updateProductBody>;

export const ownListQuery = pageQuery.extend({
  status: z.enum(["draft", "active", "archived"]).optional(),
  q: z.string().trim().max(100).optional(),
});

export const uploadBody = z.object({
  contentType: z.enum(IMAGE_TYPES),
  size: z.number().int().min(1).max(MAX_IMAGE_BYTES),
});
