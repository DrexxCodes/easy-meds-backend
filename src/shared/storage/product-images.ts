import { randomUUID } from "node:crypto";
import { env } from "../../config/env.js";
import { AppError } from "../errors/app-error.js";
import { supabase } from "../supabase/client.js";

const EXT: Record<string, string> = { "image/jpeg": "jpg", "image/png": "png", "image/webp": "webp" };
// The bucket enforces the same limit and types (see the storage migration). These keep the API honest and fail early.
export const MAX_IMAGE_BYTES = 2 * 1024 * 1024;
export const IMAGE_TYPES = Object.keys(EXT) as [string, ...string[]];

const bucket = () => supabase.storage.from(env.SUPABASE_PRODUCT_BUCKET);

// Where the browser loads an image from: the CDN if one is configured, else the bucket's public URL.
export function assetUrl(key: string): string {
  return env.ASSET_BASE_URL ? `${env.ASSET_BASE_URL.replace(/\/$/, "")}/${key}` : bucket().getPublicUrl(key).data.publicUrl;
}

// The browser uploads straight to Supabase Storage with this single-use URL (a plain PUT of the file bytes with its
// content-type), so image bytes never pass through the API. The URL only works for the key chosen here.
export async function presignProductImage(wholesalerId: string, contentType: string) {
  const key = `products/${wholesalerId}/${randomUUID()}.${EXT[contentType]}`;
  const { data, error } = await bucket().createSignedUploadUrl(key);
  if (error || !data) throw new AppError(502, "storage_unavailable", "Image storage is not available right now");
  return { key, uploadUrl: data.signedUrl, publicUrl: assetUrl(key) };
}

export const STORE_IMAGE_KINDS = ["logo", "cover"] as const;
export type StoreImageKind = (typeof STORE_IMAGE_KINDS)[number];

// Same bucket and limits as product photos, under the wholesaler's own stores/ folder. The kind is part of the file
// name so a key can be checked later: only a key this wholesaler was handed for that kind can be saved as it.
export async function presignStoreImage(wholesalerId: string, kind: StoreImageKind, contentType: string) {
  const key = `${storeKeyPrefix(wholesalerId, kind)}${randomUUID()}.${EXT[contentType]}`;
  const { data, error } = await bucket().createSignedUploadUrl(key);
  if (error || !data) throw new AppError(502, "storage_unavailable", "Image storage is not available right now");
  return { key, uploadUrl: data.signedUrl, publicUrl: assetUrl(key) };
}

export const storeKeyPrefix = (wholesalerId: string, kind: StoreImageKind) => `stores/${wholesalerId}/${kind}-`;
