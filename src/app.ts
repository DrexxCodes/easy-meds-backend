import Fastify from "fastify";
import cookie from "@fastify/cookie";
import cors from "@fastify/cors";
import helmet from "@fastify/helmet";
import rateLimit from "@fastify/rate-limit";
import { env, isProd } from "./config/env.js";
import { corsOptions } from "./shared/http/cors.js";
import { loggerOptions, requestId } from "./shared/http/hardening.js";
import { errorHandler } from "./shared/errors/handler.js";
import { supabase } from "./shared/supabase/client.js";
import { adminRoutes } from "./modules/admin/routes.js";
import { authRoutes } from "./modules/auth/routes.js";
import { settingsRoutes } from "./modules/settings/routes.js";
import { catalogRoutes } from "./modules/catalog/routes.js";
import { catalogAdminRoutes } from "./modules/catalog/admin.js";
import { categoryAdminRoutes } from "./modules/categories/routes.js";
import { productRoutes } from "./modules/products/routes.js";
import { inventoryRoutes } from "./modules/inventory/routes.js";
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
import { analyticsRoutes } from "./modules/analytics/routes.js";
import { reportRoutes } from "./modules/reports/routes.js";
import { withdrawalAdminRoutes, withdrawalRoutes } from "./modules/withdrawals/routes.js";

export async function buildApp() {
  const app = Fastify({
    logger: loggerOptions(isProd),
    trustProxy: true,
    requestIdHeader: false,
    genReqId: (req) => requestId(req.headers["x-request-id"]),
    bodyLimit: 1_048_576,
  });
  app.addHook("onSend", async (req, reply) => {
    reply.header("x-request-id", req.id);
  });

  await app.register(helmet);
  await app.register(cors, corsOptions(env.WEB_ORIGIN));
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

  // Readiness is for the load balancer: the database must answer and the schema must be migrated to this release.
  // /health stays a cheap "the process is up" check.
  app.get("/ready", async (_req, reply) => {
    const checks: Record<string, boolean> = {};
    for (const [name, table] of [["settings", "platform_settings"], ["analytics", "analytics_daily"], ["reports", "reports"]] as const) {
      const { error } = await supabase.from(table).select("*", { head: true, count: "exact" }).limit(1);
      checks[name] = !error;
    }
    const ok = Object.values(checks).every(Boolean);
    return reply.status(ok ? 200 : 503).send({ ok, checks });
  });

  await app.register(authRoutes);
  await app.register(userRoutes);
  await app.register(verificationRoutes);
  await app.register(settingsRoutes);
  await app.register(adminRoutes);
  await app.register(catalogRoutes);
  await app.register(categoryAdminRoutes);
  await app.register(catalogAdminRoutes);
  await app.register(productRoutes);
  await app.register(inventoryRoutes);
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
  await app.register(analyticsRoutes);
  await app.register(reportRoutes);
  await app.register(paystackWebhookRoutes);

  return app;
}
