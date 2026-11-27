import { z } from "zod";
import { NIGERIAN_STATES } from "../../config/nigeria.js";
import { plainText } from "../../shared/security/plain-text.js";

export const PROFESSIONS = ["doctor", "pharmacist", "nurse", "other"] as const;

const base = {
  email: z.string().trim().toLowerCase().max(254).pipe(z.email()),
  password: z.string().min(10, "Use at least 10 characters").max(200),
  fullName: z.string().trim().min(2).max(120),
  phone: z.string().trim().regex(/^\+?[0-9 ]{8,16}$/, "Enter a valid phone number"),
  // Everyone says who they are. "Other" comes with a short description.
  profession: z.enum(PROFESSIONS, "Choose who you are"),
  professionOther: plainText(60).optional(),
};

// Anyone can sign up. No registration number is needed: proof (the Premises Licence and supporting documents) is
// uploaded afterwards, and the account cannot buy or sell until an admin has verified it.
export const registerBody = z
  .discriminatedUnion("role", [
    z.object({
      ...base,
      role: z.literal("customer"),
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
    }),
  ])
  .superRefine((b, ctx) => {
    if (b.profession === "other" && (b.professionOther ?? "").length < 2) {
      ctx.addIssue({ code: "custom", path: ["professionOther"], message: "Tell us what you do" });
    }
  });
export type RegisterBody = z.infer<typeof registerBody>;

export const loginBody = z.object({ email: z.string().trim().toLowerCase().pipe(z.email()), password: z.string().min(1).max(200) });
export const resetRequestBody = z.object({ email: z.string().trim().toLowerCase().pipe(z.email()) });
// "token" is the token_hash from the Supabase recovery email link (see the README for the email template).
export const resetConfirmBody = z.object({ token: z.string().min(20).max(200), password: base.password });
