import { z } from "zod";
import { MAX_TIER_COINS } from "../../config/constants.js";

const kobo = z.number().int().min(0).max(1_000_000_000);
const bps = z.number().int().min(0).max(10_000);

export const updateSettingsBody = z.object({
  buyerFeeBps: bps,
  buyerFeeFlatKobo: kobo,
  withdrawalFeeBps: bps,
  withdrawalFeeFlatKobo: kobo,
  deliveryFeeKobo: kobo, // one uniform delivery fee for the whole platform
  holdHours: z.number().int().min(0).max(24 * 30),
  coinsPerNaira: z.number().min(0).max(1000),
  reservedSlugs: z.array(z.string().regex(/^[a-z0-9-]{1,30}$/)).max(200),
  // Coins a buyer must hold to ride free. null switches free delivery off. Left out, the current value is kept.
  freeDeliveryCoins: z.number().int().min(1).max(MAX_TIER_COINS).nullable().optional(),
});
export type UpdateSettingsBody = z.infer<typeof updateSettingsBody>;
// What is actually saved: freeDeliveryCoins is always decided by the time it reaches the repository.
export type SettingsToPublish = Omit<UpdateSettingsBody, "freeDeliveryCoins"> & { freeDeliveryCoins: number | null };
