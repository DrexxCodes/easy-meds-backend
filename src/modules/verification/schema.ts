import { z } from "zod";
import { plainText } from "../../shared/security/plain-text.js";
import { DOCUMENT_TYPES, MAX_DOCUMENT_BYTES } from "../../shared/storage/verification-documents.js";
import { pageQuery } from "../../shared/validation/parse.js";

export const addDocumentBody = z.object({
  kind: z.enum(["premises", "practice", "cac", "other"]),
  name: plainText(80, 2),
  documentKey: z.string().min(10).max(300),
});

export const uploadBody = z.object({
  contentType: z.enum(DOCUMENT_TYPES),
  size: z.number().int().positive().max(MAX_DOCUMENT_BYTES),
});

export const queueQuery = pageQuery.extend({
  status: z.enum(["submitted", "under_review", "verified", "rejected", "revoked"]).default("submitted"),
});

export const decisionBody = z
  .object({
    decision: z.enum(["under_review", "verified", "rejected", "revoked"]),
    reason: z.string().trim().max(500).optional(),
  })
  .refine((b) => !["rejected", "revoked"].includes(b.decision) || !!b.reason, {
    message: "A reason is required when rejecting or revoking",
    path: ["reason"],
  });
