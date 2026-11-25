import { z } from "zod";

export const monthQuery = z.object({ month: z.string().regex(/^\d{4}-(0[1-9]|1[0-2])$/, "Use YYYY-MM").optional() });
export const dayParam = z.object({ day: z.iso.date() });
