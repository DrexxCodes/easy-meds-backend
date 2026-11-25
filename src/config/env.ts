import { z } from "zod";

const schema = z.object({
  NODE_ENV: z.enum(["development", "test", "production"]).default("development"),
  PORT: z.coerce.number().int().default(4000),
  // Supabase project. The service role key never leaves the API: it bypasses RLS.
  SUPABASE_URL: z.string().url(),
  SUPABASE_SERVICE_ROLE_KEY: z.string().min(20),
  // Used only for user-facing Auth calls (sign in, refresh, reset email). Safe to expose, but the API is its only user.
  SUPABASE_ANON_KEY: z.string().min(20),
  SUPABASE_PRODUCT_BUCKET: z.string().default("product-images"),
  COOKIE_DOMAIN: z.string().optional().transform((v) => v || undefined),
  WEB_ORIGIN: z.string().url().default("http://localhost:3000"),
  PAYSTACK_SECRET_KEY: z.string().optional(),
  PAYSTACK_BASE_URL: z.string().url().default("https://api.paystack.co"),
  // Background job that closes unpaid checkouts. Turn off for one-off scripts and tests.
  RUN_JOBS: z.string().default("true").transform((v) => v !== "false"),
  // Optional CDN in front of the product image bucket, for example https://cdn.easymeds.ng
  ASSET_BASE_URL: z.string().url().optional(),
  SEED_ADMIN_EMAIL: z.string().email().optional(),
  SEED_ADMIN_PASSWORD: z.string().min(10).optional(),
});

export const env = schema.parse(process.env);
export const isProd = env.NODE_ENV === "production";
