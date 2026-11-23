import { z } from "zod";
import { pageQuery } from "../../shared/validation/parse.js";

export const usersQuery = pageQuery.extend({
  role: z.enum(["customer", "wholesaler", "admin"]).optional(),
  status: z.enum(["pending", "verified", "suspended", "blocked"]).optional(),
  q: z.string().trim().max(100).optional(),
});

export const statusBody = z.object({
  status: z.enum(["pending", "verified", "suspended", "blocked"]),
  reason: z.string().trim().min(3).max(500),
});
