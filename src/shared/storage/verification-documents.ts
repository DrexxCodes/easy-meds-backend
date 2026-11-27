import { randomUUID } from "node:crypto";
import { env } from "../../config/env.js";
import { AppError } from "../errors/app-error.js";
import { supabase } from "../supabase/client.js";

const EXT: Record<string, string> = { "application/pdf": "pdf", "image/jpeg": "jpg", "image/png": "png", "image/webp": "webp" };
// The bucket enforces the same limit and types (see the identity migration). These keep the API honest and fail early.
export const MAX_DOCUMENT_BYTES = 5 * 1024 * 1024;
export const DOCUMENT_TYPES = Object.keys(EXT) as [string, ...string[]];

const bucket = () => supabase.storage.from(env.SUPABASE_DOCUMENTS_BUCKET);

// Every key starts with the owner's id, so a key can be checked later: a user can only attach a file they were handed.
export const documentKeyPrefix = (userId: string) => `${userId}/`;

// The browser uploads straight to the private bucket with this single-use URL (a plain PUT of the file bytes).
export async function presignVerificationDocument(userId: string, contentType: string) {
  const key = `${documentKeyPrefix(userId)}${randomUUID()}.${EXT[contentType]}`;
  const { data, error } = await bucket().createSignedUploadUrl(key);
  if (error || !data) throw new AppError(502, "storage_unavailable", "Document storage is not available right now");
  return { key, uploadUrl: data.signedUrl };
}

// A link that opens the file for five minutes. Documents are private, so this is the only way anyone sees one.
export async function signedDocumentUrl(key: string): Promise<string> {
  const { data, error } = await bucket().createSignedUrl(key, 300);
  if (error || !data) throw new AppError(502, "storage_unavailable", "Document storage is not available right now");
  return data.signedUrl;
}

// Best effort: a file that cannot be removed is orphaned, not a reason to fail the request.
export async function removeDocumentFile(key: string): Promise<void> {
  await bucket().remove([key]).catch(() => null);
}
