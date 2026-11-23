import { randomUUID } from "node:crypto";
import { PutObjectCommand, S3Client } from "@aws-sdk/client-s3";
import { getSignedUrl } from "@aws-sdk/s3-request-presigner";
import { env } from "../../config/env.js";
import { AppError } from "../errors/app-error.js";

const EXT: Record<string, string> = { "image/jpeg": "jpg", "image/png": "png", "image/webp": "webp" };
export const MAX_IMAGE_BYTES = 2 * 1024 * 1024;
export const IMAGE_TYPES = Object.keys(EXT) as [string, ...string[]];

let client: S3Client | null = null;
function s3(): S3Client {
  if (!env.S3_BUCKET || !env.S3_ACCESS_KEY_ID || !env.S3_SECRET_ACCESS_KEY) {
    throw new AppError(501, "storage_not_configured", "Image storage is not configured yet");
  }
  client ??= new S3Client({
    region: env.S3_REGION,
    endpoint: env.S3_ENDPOINT,
    forcePathStyle: Boolean(env.S3_ENDPOINT),
    credentials: { accessKeyId: env.S3_ACCESS_KEY_ID, secretAccessKey: env.S3_SECRET_ACCESS_KEY },
  });
  return client;
}

export function assetUrl(key: string): string {
  return env.ASSET_BASE_URL ? `${env.ASSET_BASE_URL.replace(/\/$/, "")}/${key}` : key;
}

// Browser uploads straight to storage with this short-lived URL, so image bytes never pass through the API.
export async function presignProductImage(wholesalerId: string, contentType: string, size: number) {
  const key = `products/${wholesalerId}/${randomUUID()}.${EXT[contentType]}`;
  const command = new PutObjectCommand({ Bucket: env.S3_BUCKET, Key: key, ContentType: contentType, ContentLength: size });
  const uploadUrl = await getSignedUrl(s3(), command, { expiresIn: 300 });
  return { key, uploadUrl, publicUrl: assetUrl(key) };
}
