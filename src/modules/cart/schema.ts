import { z } from "zod";

export const setItemBody = z.object({
  productId: z.uuid(),
  // 0 removes the line.
  quantity: z.number().int().min(0).max(10_000),
});
