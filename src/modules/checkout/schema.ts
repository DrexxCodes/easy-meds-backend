import { z } from "zod";
import { plainText } from "../../shared/security/plain-text.js";

export const checkoutBody = z.object({
  deliveryAddress: plainText(300, 8),
  deliveryCity: plainText(80, 2),
  deliveryPhone: z.string().trim().regex(/^\+?[0-9 ]{8,16}$/, "Enter a valid phone number"),
  // The loyalty tier to spend coins on. Leave it out to pay full price.
  tierId: z.uuid().nullish(),
});
export type CheckoutBody = z.infer<typeof checkoutBody>;

export const verifyBody = z.object({ ref: z.string().regex(/^ezm-\d{10,16}-[A-Z]{3}$/) });

export const previewQuery = z.object({ tierId: z.uuid().optional() });
