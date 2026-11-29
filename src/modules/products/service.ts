import { badRequest, notFound } from "../../shared/errors/app-error.js";
import { presignProductImage } from "../../shared/storage/product-images.js";
import { mapAppCode } from "../../shared/supabase/errors.js";
import { lagosDate } from "../../shared/time/lagos.js";
import { isActiveCategory } from "../categories/repo.js";
import { toProductDto } from "../catalog/dto.js";
import { archiveOwn, costsOf, findOwn, insertProduct, listOwn, updateOwn } from "./repo.js";
import type { CreateProductBody, UpdateProductBody } from "./schema.js";

function checkImageKeys(wholesalerId: string, keys: string[]) {
  const prefix = `products/${wholesalerId}/`;
  if (keys.some((k) => !k.startsWith(prefix) || k.includes(".."))) throw badRequest("Invalid image", "bad_image_key");
}

function checkExpiry(expiryDate: string, status?: string) {
  if (status === "active" && expiryDate <= lagosDate(new Date())) {
    throw badRequest("An active product cannot be expired", "expired_product");
  }
}

// Wholesalers can only sell in categories the super admin has switched on.
async function checkCategory(categoryId: string) {
  if (!(await isActiveCategory(categoryId))) throw badRequest("Choose one of the available categories", "bad_category");
}

export async function createProduct(wholesalerId: string, body: CreateProductBody) {
  await checkCategory(body.categoryId);
  checkImageKeys(wholesalerId, body.imageKeys);
  checkExpiry(body.expiryDate, body.status);
  return insertProduct(wholesalerId, body);
}

export async function updateProduct(wholesalerId: string, id: string, body: UpdateProductBody) {
  const current = await findOwn(wholesalerId, id);
  if (!current || current.status === "archived") throw notFound("Product not found");
  if (body.imageKeys) checkImageKeys(wholesalerId, body.imageKeys);
  // A drug may stay in a category that was switched off later. Moving it into one needs the category to be on.
  if (body.categoryId && body.categoryId !== current.category_id) await checkCategory(body.categoryId);
  checkExpiry(body.expiryDate ?? current.expiry_date.slice(0, 10), body.status ?? current.status);
  try {
    await updateOwn(wholesalerId, id, body);
  } catch (err) {
    mapAppCode(err, { not_found: () => notFound("Product not found") });
  }
}

export async function archiveProduct(wholesalerId: string, id: string) {
  if (!(await archiveOwn(wholesalerId, id))) throw notFound("Product not found");
}

// The seller's own view of a drug carries the cost price. The public view never does.
export async function getOwn(wholesalerId: string, id: string) {
  const row = await findOwn(wholesalerId, id);
  if (!row) throw notFound("Product not found");
  const costs = await costsOf(wholesalerId, [id]);
  return { ...toProductDto(row), costPriceKobo: costs.get(id) ?? null };
}

export async function myProducts(wholesalerId: string, f: { status?: string; q?: string }, page: number, pageSize: number) {
  const { rows, total } = await listOwn(wholesalerId, f, pageSize, (page - 1) * pageSize);
  const costs = await costsOf(wholesalerId, rows.map((r) => r.id));
  return { items: rows.map((r) => ({ ...toProductDto(r), costPriceKobo: costs.get(r.id) ?? null })), total, page, pageSize };
}

export const imageUploadUrl = presignProductImage;
