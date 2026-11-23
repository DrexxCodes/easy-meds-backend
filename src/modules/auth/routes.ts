import type { FastifyInstance, FastifyReply } from "fastify";
import { ACCESS_TOKEN_TTL_SECONDS, REFRESH_COOKIE } from "../../config/constants.js";
import { isProd } from "../../config/env.js";
import { unauthorized } from "../../shared/errors/app-error.js";
import { clearSessionCookies, setSessionCookies } from "./cookies.js";
import { loginBody, registerBody, resetConfirmBody, resetRequestBody } from "./schema.js";
import { confirmReset, endSession, login, register, requestReset, rotateSession, startSession } from "./service.js";
import type { UserRole } from "../../shared/permissions/roles.js";

const limit = (max: number, timeWindow: string) => ({ config: { rateLimit: { max, timeWindow } } });

export async function authRoutes(app: FastifyInstance) {
  const issue = async (reply: FastifyReply, user: { id: string; role: UserRole }, refresh: string) => {
    const access = app.jwt.sign({ sub: user.id, role: user.role }, { expiresIn: ACCESS_TOKEN_TTL_SECONDS });
    setSessionCookies(reply, access, refresh);
  };

  app.post("/auth/register", limit(10, "1 hour"), async (req, reply) => {
    const userId = await register(registerBody.parse(req.body));
    return reply.status(201).send({ id: userId, status: "pending" });
  });

  app.post("/auth/login", limit(8, "1 minute"), async (req, reply) => {
    const { email, password } = loginBody.parse(req.body);
    const user = await login(email, password);
    await issue(reply, user, await startSession(user.id));
    return { id: user.id, role: user.role, status: user.status };
  });

  app.post("/auth/refresh", limit(30, "1 minute"), async (req, reply) => {
    const raw = req.cookies[REFRESH_COOKIE];
    if (!raw) throw unauthorized();
    try {
      const { user, refreshToken } = await rotateSession(raw);
      await issue(reply, user, refreshToken);
      return { ok: true };
    } catch (err) {
      clearSessionCookies(reply);
      throw err;
    }
  });

  app.post("/auth/logout", async (req, reply) => {
    const raw = req.cookies[REFRESH_COOKIE];
    if (raw) await endSession(raw);
    clearSessionCookies(reply);
    return { ok: true };
  });

  // Always answers the same way so the endpoint cannot be used to discover which emails exist.
  app.post("/auth/reset-password", limit(5, "1 hour"), async (req) => {
    const { email } = resetRequestBody.parse(req.body);
    const result = await requestReset(email);
    if (result && !isProd) req.log.info({ resetToken: result.token }, "dev only: password reset token");
    return { ok: true };
  });

  app.post("/auth/reset-password/confirm", limit(10, "1 hour"), async (req) => {
    const { token, password } = resetConfirmBody.parse(req.body);
    await confirmReset(token, password);
    return { ok: true };
  });
}
