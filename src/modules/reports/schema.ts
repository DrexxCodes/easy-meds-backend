import { z } from "zod";
import { plainText } from "../../shared/security/plain-text.js";

export const TARGETS = ["user", "product", "order"] as const;
export const REASONS = ["fake_or_expired", "wrong_item", "not_delivered", "abusive", "fraud", "other"] as const;
export const STATUSES = ["open", "reviewing", "resolved", "dismissed"] as const;

export const createReportBody = z.object({
  targetType: z.enum(TARGETS),
  targetId: z.uuid(),
  reason: z.enum(REASONS),
  details: plainText(1000, 3),
});

export const adminListQuery = z.object({
  status: z.enum(STATUSES).optional(),
  page: z.coerce.number().int().min(1).default(1),
  pageSize: z.coerce.number().int().min(1).max(50).default(20),
});

export const updateReportBody = z
  .object({
    status: z.enum(["reviewing", "resolved", "dismissed", "open"]),
    note: plainText(1000, 1).optional(),
    actionTaken: plainText(300, 1).optional(),
    reopen: z.boolean().optional(),
  });

export type CreateReportBody = z.infer<typeof createReportBody>;
export type UpdateReportBody = z.infer<typeof updateReportBody>;
