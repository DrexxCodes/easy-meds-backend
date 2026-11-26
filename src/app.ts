import Fastify from "fastify";
import cookie from "@fastify/cookie";
import cors from "@fastify/cors";
import helmet from "@fastify/helmet";
import rateLimit from "@fastify/rate-limit";
import { env, isProd } from "./config/env.js";
import { errorHandler } from "./shared/errors/handler.js";
import { supabase } from "./shared/supabase/client.js";
import { adminRoutes } from "./modules/admin/routes.js";
import { authRoutes } from "./modules/auth/routes.js";
import { settingsRoutes } from "./modules/settings/routes.js";
import { catalogRoutes } from "./modules/catalog/routes.js";
import { categoryAdminRoutes } from "./modules/categories/routes.js";
import { productRoutes } from "./modules/products/routes.js";
import { wholesalerRoutes } from "./modules/wholesalers/routes.js";
import { cartRoutes } from "./modules/cart/routes.js";
import { checkoutRoutes } from "./modules/checkout/routes.js";
import { orderRoutes } from "./modules/orders/routes.js";
import { paymentAdminRoutes, paystackWebhookRoutes } from "./modules/payments/routes.js";
import { userRoutes } from "./modules/users/routes.js";
import { verificationRoutes } from "./modules/verification/routes.js";
import { bankAccountRoutes } from "./modules/bank-accounts/routes.js";
import { walletRoutes } from "./modules/wallet/routes.js";
import { loyaltyAdminRoutes, loyaltyRoutes } from "./modules/loyalty/routes.js";
import { withdrawalAdminRoutes, withdrawalRoutes } from "./modules/withdrawals/routes.js";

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
  await app.register(rateLimit, { global: true, max: 300, timeWindow: "1 minute" });
  app.setErrorHandler(errorHandler);

  // The web client sends content-type: application/json on every call, including POSTs with no body (logout, refresh).
  // Fastify rejects that by default, so an empty JSON body is accepted here as "no body". Bad JSON is still a 400.
  app.removeContentTypeParser("application/json");
  app.addContentTypeParser("application/json", { parseAs: "string" }, (_req, body, done) => {
    if (body === "") return done(null, undefined);
    try {
      done(null, JSON.parse(body as string));
    } catch {
      done(Object.assign(new Error("Invalid JSON body"), { statusCode: 400 }), undefined);
    }
  });

  app.get("/health", async () => {
    const { error } = await supabase.from("platform_settings").select("version").limit(1);
    if (error) throw error;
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
  await app.register(cartRoutes);
  await app.register(checkoutRoutes);
  await app.register(orderRoutes);
  await app.register(paymentAdminRoutes);
  await app.register(walletRoutes);
  await app.register(bankAccountRoutes);
  await app.register(withdrawalRoutes);
  await app.register(withdrawalAdminRoutes);
  await app.register(loyaltyRoutes);
  await app.register(loyaltyAdminRoutes);
  await app.register(paystackWebhookRoutes);

  return app;
}
