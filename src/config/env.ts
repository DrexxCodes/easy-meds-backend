import { z } from "zod";

const schema = z.object({
  NODE_ENV: z.enum(["development", "test", "production"]).default("development"),
  PORT: z.coerce.number().int().default(4000),
  DATABASE_URL: z.string().min(1),
  JWT_SECRET: z.string().min(32),
  COOKIE_DOMAIN: z.string().optional().transform((v) => v || undefined),
  WEB_ORIGIN: z.string().url().default("http://localhost:3000"),
  // Optional S3-compatible storage for product images. Without it the upload endpoint answers 501.
  S3_ENDPOINT: z.string().url().optional(),
  S3_REGION: z.string().default("auto"),
  S3_BUCKET: z.string().optional(),
  S3_ACCESS_KEY_ID: z.string().optional(),
  S3_SECRET_ACCESS_KEY: z.string().optional(),
  ASSET_BASE_URL: z.string().url().optional(),
  SEED_ADMIN_EMAIL: z.string().email().optional(),
  SEED_ADMIN_PASSWORD: z.string().min(10).optional(),
});

export const env = schema.parse(process.env);
export const isProd = env.NODE_ENV === "production";
