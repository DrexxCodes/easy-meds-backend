import { z } from "zod";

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
});
export type UpdateSettingsBody = z.infer<typeof updateSettingsBody>;
