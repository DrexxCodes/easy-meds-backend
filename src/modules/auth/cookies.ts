import type { FastifyReply } from "fastify";
import { env, isProd } from "../../config/env.js";
import { ACCESS_COOKIE, REFRESH_COOKIE, REFRESH_COOKIE_DAYS } from "../../config/constants.js";

const sameSite = env.COOKIE_SAMESITE ?? (env.DEMO_MODE ? "none" : "lax");
// Browsers reject SameSite=None cookies unless they are Secure.
const base = { httpOnly: true, secure: isProd || sameSite === "none", sameSite, domain: env.COOKIE_DOMAIN };

export type SessionTokens = { accessToken: string; refreshToken: string; expiresIn: number };

// Both cookies hold Supabase Auth tokens. The access cookie lives exactly as long as the access token (set in the
// Supabase dashboard, one hour by default). The refresh cookie is only sent to /auth.
export function setSessionCookies(reply: FastifyReply, s: SessionTokens) {
  reply.setCookie(ACCESS_COOKIE, s.accessToken, { ...base, path: "/", maxAge: s.expiresIn });
  reply.setCookie(REFRESH_COOKIE, s.refreshToken, { ...base, path: env.COOKIE_REFRESH_PATH, maxAge: REFRESH_COOKIE_DAYS * 86_400 });
}

export function clearSessionCookies(reply: FastifyReply) {
  reply.clearCookie(ACCESS_COOKIE, { ...base, path: "/" });
  reply.clearCookie(REFRESH_COOKIE, { ...base, path: env.COOKIE_REFRESH_PATH });
}
