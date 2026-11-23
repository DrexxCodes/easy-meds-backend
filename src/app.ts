import Fastify from "fastify";
import cookie from "@fastify/cookie";
import cors from "@fastify/cors";
import helmet from "@fastify/helmet";
import jwt from "@fastify/jwt";
import rateLimit from "@fastify/rate-limit";
import { ACCESS_COOKIE } from "./config/constants.js";
import { env, isProd } from "./config/env.js";
import { errorHandler } from "./shared/errors/handler.js";
import { pool } from "./shared/db/pool.js";
import { adminRoutes } from "./modules/admin/routes.js";
import { authRoutes } from "./modules/auth/routes.js";
import { settingsRoutes } from "./modules/settings/routes.js";
import { catalogRoutes } from "./modules/catalog/routes.js";
import { categoryAdminRoutes } from "./modules/categories/routes.js";
import { productRoutes } from "./modules/products/routes.js";
import { wholesalerRoutes } from "./modules/wholesalers/routes.js";
import { userRoutes } from "./modules/users/routes.js";
import { verificationRoutes } from "./modules/verification/routes.js";

export async function buildApp() {
  const app = Fastify({ logger: { level: isProd ? "info" : "debug" }, trustProxy: true });

  await app.register(helmet);
  // Credentials are allowed only from the web app and its store subdomains.
  await app.register(cors, {
    credentials: true,
    origin: (origin, cb) => {
      if (!origin) return cb(null, true);
      const root = new URL(env.WEB_ORIGIN).host;
      const host = new URL(origin).host;
      cb(null, host === root || host.endsWith(`.${root}`));
    },
  });
  await app.register(cookie);
  await app.register(jwt, { secret: env.JWT_SECRET, cookie: { cookieName: ACCESS_COOKIE, signed: false } });
  await app.register(rateLimit, { global: true, max: 300, timeWindow: "1 minute" });
  app.setErrorHandler(errorHandler);

  app.get("/health", async () => {
    await pool.query("SELECT 1");
    return { ok: true };
  });

  await app.register(authRoutes);
  await app.register(userRoutes);
  await app.register(verificationRoutes);
  await app.register(settingsRoutes);
  await app.register(adminRoutes);
  await app.register(catalogRoutes);
  await app.register(categoryAdminRoutes);
  await app.register(productRoutes);
  await app.register(wholesalerRoutes);

  return app;
}
