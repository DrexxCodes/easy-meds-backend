import { z } from "zod";
import { pageQuery } from "../../shared/validation/parse.js";

export const regNumber = z.string().trim().min(4).max(40);

// Resubmission after a rejection or revocation. Wholesalers pick CAC or Premises.
export const resubmitBody = z.object({
  kind: z.enum(["pcn", "cac", "premises"]),
  number: regNumber,
  documentKey: z.string().max(300).optional(),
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
