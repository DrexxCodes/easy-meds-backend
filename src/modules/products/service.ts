import { pool } from "../../shared/db/pool.js";
import { withTx } from "../../shared/db/tx.js";
import { badRequest, notFound } from "../../shared/errors/app-error.js";
import { presignProductImage } from "../../shared/storage/s3.js";
import { lagosDate } from "../../shared/time/lagos.js";
import { toProductDto } from "../catalog/dto.js";
import { archiveOwn, findOwn, insertProduct, listOwn, replaceImages, updateOwn } from "./repo.js";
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

export async function createProduct(wholesalerId: string, body: CreateProductBody) {
  checkImageKeys(wholesalerId, body.imageKeys);
  checkExpiry(body.expiryDate, body.status);
  return withTx(async (db) => {
    const id = await insertProduct(db, wholesalerId, body);
    await replaceImages(db, id, body.imageKeys);
    return id;
  });
}

export async function updateProduct(wholesalerId: string, id: string, body: UpdateProductBody) {
  const current = await findOwn(pool, wholesalerId, id);
  if (!current || current.status === "archived") throw notFound("Product not found");
  const { imageKeys, ...fields } = body;
  if (imageKeys) checkImageKeys(wholesalerId, imageKeys);
  checkExpiry(fields.expiryDate ?? String(current.expiry_date).slice(0, 10), fields.status ?? current.status);
  await withTx(async (db) => {
    if (!(await updateOwn(db, wholesalerId, id, fields))) throw notFound("Product not found");
    if (imageKeys) await replaceImages(db, id, imageKeys);
  });
}

export async function archiveProduct(wholesalerId: string, id: string) {
  if (!(await archiveOwn(pool, wholesalerId, id))) throw notFound("Product not found");
}

export async function getOwn(wholesalerId: string, id: string) {
  const row = await findOwn(pool, wholesalerId, id);
  if (!row) throw notFound("Product not found");
  return toProductDto(row);
}

export async function myProducts(wholesalerId: string, f: { status?: string; q?: string }, page: number, pageSize: number) {
  const rows = await listOwn(pool, wholesalerId, f, pageSize, (page - 1) * pageSize);
  return { items: rows.map(toProductDto), total: Number(rows[0]?.total ?? 0), page, pageSize };
}

export const imageUploadUrl = presignProductImage;
