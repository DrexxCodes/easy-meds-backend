import { z } from "zod";

export const withdrawBody = z.object({
  day: z.iso.date(),
  bankAccountId: z.uuid(),
  // The figures the wholesaler saw and confirmed. The database refuses if the day has moved since.
  expectedGrossKobo: z.number().int().positive(),
  expectedFeeKobo: z.number().int().min(0),
});
export type WithdrawBody = z.infer<typeof withdrawBody>;

export const adminListQuery = z.object({
  q: z.string().trim().max(60).optional(),
  status: z.enum(["pending", "processing", "success", "failed", "reversed"]).optional(),
});
