import { z } from "zod";
import { plainText } from "../../shared/security/plain-text.js";

export const setItemBody = z.object({
  productId: z.uuid(),
  // 0 removes the line.
  quantity: z.number().int().min(0).max(10_000),
});

// A short note for the seller on one cart line. Empty, or null, clears it.
export const NOTE_MAX = 300;
export const noteBody = z.object({ note: plainText(NOTE_MAX).nullable() });
