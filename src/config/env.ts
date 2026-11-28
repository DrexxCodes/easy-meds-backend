import { z } from "zod";

// A blank value in .env ("KEY=") counts as not set, so optional settings can be left empty.
const optional = <T extends z.ZodType>(type: T) => z.preprocess((v) => (v === "" ? undefined : v), type.optional());

const schema = z.object({
  NODE_ENV: z.enum(["development", "test", "production"]).default("development"),
  PORT: z.coerce.number().int().default(4000),
  // Supabase project. The service role key never leaves the API: it bypasses RLS.
  SUPABASE_URL: z.string().url(),
  SUPABASE_SERVICE_ROLE_KEY: z.string().min(20),
  // Used only for user-facing Auth calls (sign in, refresh, reset email). Safe to expose, but the API is its only user.
  SUPABASE_ANON_KEY: z.string().min(20),
  SUPABASE_PRODUCT_BUCKET: z.string().default("product-images"),
  // Private bucket for licence documents. Never public: every read goes through a short-lived signed link.
  SUPABASE_DOCUMENTS_BUCKET: z.string().default("verification-documents"),
  COOKIE_DOMAIN: optional(z.string()),
  // "lax" suits a web app and API that share a parent domain. "none" lets the sign-in cookies travel between unrelated
  // domains (for example a vercel.app frontend and an onrender.com API); it needs https. Defaults to "none" in DEMO_MODE.
  // Path the refresh cookie is sent to. "/auth" normally; "/api/auth" when the web app forwards /api/* to this API.
  COOKIE_REFRESH_PATH: z.string().default("/auth"),
  COOKIE_SAMESITE: optional(z.enum(["lax", "strict", "none"])),
  WEB_ORIGIN: z.string().url().default("http://localhost:3000"),
  PAYSTACK_SECRET_KEY: optional(z.string()),
  PAYSTACK_BASE_URL: z.string().url().default("https://api.paystack.co"),
  // Demo/staging switch. When "true", the production safety checks are logged as warnings instead of stopping the server,
  // so the platform can run live with Paystack test keys. Leave it unset for the real launch.
  DEMO_MODE: z.string().default("false").transform((v) => v === "true"),
  // Background job that closes unpaid checkouts. Turn off for one-off scripts and tests.
  RUN_JOBS: z.string().default("true").transform((v) => v !== "false"),
  // Optional CDN in front of the product image bucket, for example https://cdn.easymeds.ng
  ASSET_BASE_URL: optional(z.string().url()),
  SEED_ADMIN_EMAIL: optional(z.string().email()),
  SEED_ADMIN_PASSWORD: optional(z.string().min(10)),
});

export const env = schema.parse(process.env);
export const isProd = env.NODE_ENV === "production";
