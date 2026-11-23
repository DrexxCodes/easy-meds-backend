import type { FastifyReply } from "fastify";
import { env, isProd } from "../../config/env.js";
import { ACCESS_COOKIE, ACCESS_TOKEN_TTL_SECONDS, REFRESH_COOKIE, REFRESH_TOKEN_TTL_DAYS } from "../../config/constants.js";

const base = { httpOnly: true, secure: isProd, sameSite: "lax" as const, domain: env.COOKIE_DOMAIN };

export function setSessionCookies(reply: FastifyReply, accessToken: string, refreshToken: string) {
  reply.setCookie(ACCESS_COOKIE, accessToken, { ...base, path: "/", maxAge: ACCESS_TOKEN_TTL_SECONDS });
  reply.setCookie(REFRESH_COOKIE, refreshToken, { ...base, path: "/auth", maxAge: REFRESH_TOKEN_TTL_DAYS * 86_400 });
}

export function clearSessionCookies(reply: FastifyReply) {
  reply.clearCookie(ACCESS_COOKIE, { ...base, path: "/" });
  reply.clearCookie(REFRESH_COOKIE, { ...base, path: "/auth" });
}
