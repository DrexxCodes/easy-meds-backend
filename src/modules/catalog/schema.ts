import { z } from "zod";
import { pageQuery } from "../../shared/validation/parse.js";

export const listQuery = pageQuery.extend({
  q: z.string().trim().max(100).optional(),
  category: z.string().trim().max(60).optional(),
  sort: z.enum(["recent", "price_asc", "price_desc"]).default("recent"),
});
export type ListQuery = z.infer<typeof listQuery>;

export const slugParam = z.object({ slug: z.string().trim().toLowerCase().max(40) });
