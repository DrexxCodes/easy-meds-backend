import { z } from "zod";
import { NIGERIAN_STATES } from "../../config/nigeria.js";
import { plainText } from "../../shared/security/plain-text.js";
import { regNumber } from "../verification/schema.js";

const base = {
  email: z.string().trim().toLowerCase().max(254).pipe(z.email()),
  password: z.string().min(10, "Use at least 10 characters").max(200),
  fullName: z.string().trim().min(2).max(120),
  phone: z.string().trim().regex(/^\+?[0-9 ]{8,16}$/, "Enter a valid phone number"),
};

// Anyone can sign up as long as they supply the registration details for their role.
// The admin verifies them by hand and can revoke later.
export const registerBody = z.discriminatedUnion("role", [
  z.object({
    ...base,
    role: z.literal("customer"),
    pcnNumber: regNumber,
    businessName: plainText(120).optional(),
  }),
  z.object({
    ...base,
    role: z.literal("wholesaler"),
    businessName: plainText(120, 2),
    state: z.enum(NIGERIAN_STATES, "Choose your state"),
    city: plainText(60, 2),
    address: plainText(200, 5),
    slug: z.string().trim().toLowerCase().regex(/^[a-z0-9][a-z0-9-]{1,28}[a-z0-9]$/, "3 to 30 letters, numbers or dashes"),
    registrationKind: z.enum(["cac", "premises"]),
    registrationNumber: regNumber,
  }),
]);
export type RegisterBody = z.infer<typeof registerBody>;

export const loginBody = z.object({ email: z.string().trim().toLowerCase().pipe(z.email()), password: z.string().min(1).max(200) });
export const resetRequestBody = z.object({ email: z.string().trim().toLowerCase().pipe(z.email()) });
// "token" is the token_hash from the Supabase recovery email link (see the README for the email template).
export const resetConfirmBody = z.object({ token: z.string().min(20).max(200), password: base.password });
