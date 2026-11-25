import type { FastifyInstance } from "fastify";
import { ACCESS_COOKIE, REFRESH_COOKIE } from "../../config/constants.js";
import { unauthorized } from "../../shared/errors/app-error.js";
import { clearSessionCookies, setSessionCookies } from "./cookies.js";
import { loginBody, registerBody, resetConfirmBody, resetRequestBody } from "./schema.js";
import { confirmReset, endSession, login, register, requestReset, rotateSession } from "./service.js";

const limit = (max: number, timeWindow: string) => ({ config: { rateLimit: { max, timeWindow } } });

export async function authRoutes(app: FastifyInstance) {
  app.post("/auth/register", limit(10, "1 hour"), async (req, reply) => {
    const userId = await register(registerBody.parse(req.body));
    return reply.status(201).send({ id: userId, status: "pending" });
  });

  app.post("/auth/login", limit(8, "1 minute"), async (req, reply) => {
    const { email, password } = loginBody.parse(req.body);
    const { user, tokens } = await login(email, password);
    setSessionCookies(reply, tokens);
    return { id: user.id, role: user.role, status: user.status };
  });

  app.post("/auth/refresh", limit(30, "1 minute"), async (req, reply) => {
    const raw = req.cookies[REFRESH_COOKIE];
    if (!raw) throw unauthorized();
    try {
      const { tokens } = await rotateSession(raw);
      setSessionCookies(reply, tokens);
      return { ok: true };
    } catch (err) {
      clearSessionCookies(reply);
      throw err;
    }
  });

  app.post("/auth/logout", async (req, reply) => {
    await endSession(req.cookies[ACCESS_COOKIE], req.cookies[REFRESH_COOKIE]).catch((err) => req.log.warn({ err }, "logout could not reach Supabase"));
    clearSessionCookies(reply);
    return { ok: true };
  });

  // Always answers the same way so the endpoint cannot be used to discover which emails exist.
  app.post("/auth/reset-password", limit(5, "1 hour"), async (req) => {
    const { email } = resetRequestBody.parse(req.body);
    const failure = await requestReset(email).catch((err) => String(err));
    if (failure) req.log.warn({ failure }, "password reset email not sent");
    return { ok: true };
  });

  app.post("/auth/reset-password/confirm", limit(10, "1 hour"), async (req) => {
    const { token, password } = resetConfirmBody.parse(req.body);
    await confirmReset(token, password);
    return { ok: true };
  });
}
