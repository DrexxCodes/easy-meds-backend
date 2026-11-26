import { z } from "zod";
import { MAX_TIER_COINS, MAX_TIER_PERCENT_BPS } from "../../config/constants.js";
import { plainText } from "../../shared/security/plain-text.js";

const percentBps = z.number().int().min(1).max(MAX_TIER_PERCENT_BPS);
const coinsRequired = z.number().int().min(1).max(MAX_TIER_COINS);

export const createTierBody = z.object({ percentBps, coinsRequired });

// Send only what changes. Switching a tier off is { active: false }.
export const updateTierBody = z
  .object({ percentBps: percentBps.optional(), coinsRequired: coinsRequired.optional(), active: z.boolean().optional() })
  .refine((b) => b.percentBps !== undefined || b.coinsRequired !== undefined || b.active !== undefined, "Nothing to change");

export const reverseBody = z.object({
  ref: z.string().regex(/^ezm-\d{10,16}-[A-Z]{3}$/),
  reason: plainText(300, 3),
  // A full refund gives the coins the buyer spent on the discount back too.
  returnRedeemed: z.boolean().default(true),
});

export type CreateTierBody = z.infer<typeof createTierBody>;
export type UpdateTierBody = z.infer<typeof updateTierBody>;
export type ReverseBody = z.infer<typeof reverseBody>;
